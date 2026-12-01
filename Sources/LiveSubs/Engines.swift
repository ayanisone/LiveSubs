import Foundation

protocol STTEngineDelegate: AnyObject {
    func sttPartial(_ text: String, language: String?)
    func sttFinal(_ text: String, language: String?)
    func sttLanguage(_ language: String)
    func sttStatus(_ text: String, isError: Bool)
}

/// Shared WebSocket plumbing for streaming STT.
///
/// Signal-flow wise this is a send that only opens when the gate does: the socket
/// connects on the first chunk, buffers audio until the server says the session
/// started, and hangs up after 20 s without audio so idle time isn't billed.
class WebSocketEngine {
    weak var delegate: STTEngineDelegate?

    let q = DispatchQueue(label: "livesubs.engine")
    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private var ready = false
    private var backlog: [Data] = []
    private var lastAudio = Date.distantPast
    private var lastSend = Date.distantPast
    private var openedAt = Date.distantPast
    private var generation = 0
    private var failures = 0
    private var blockedUntil = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var isShutDown = false

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        session = URLSession(configuration: cfg)
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // MARK: Subclass hooks

    var name: String { "Engine" }
    var idleSeconds: TimeInterval { 20 }
    func makeRequest() -> URLRequest? { nil }
    func encodeAudio(_ pcm: Data) -> String { "" }
    func keepAliveMessage() -> String? { nil }
    func closeMessage() -> String? { nil }
    func handle(_ obj: [String: Any]) {}
    func fatalCloseCodes() -> Set<Int> { [1003, 4000, 4001, 4003] }

    // MARK: API (any thread)

    func sendAudio(_ pcm: Data) {
        q.async {
            guard !self.isShutDown else { return }
            self.lastAudio = Date()
            if self.task == nil { self.connect() }
            if self.ready {
                self.send(self.encodeAudio(pcm))
            } else {
                self.backlog.append(pcm)
                if self.backlog.count > 80 { self.backlog.removeFirst(self.backlog.count - 80) }
            }
        }
    }

    func shutdown() {
        q.sync {
            isShutDown = true
            closeSocket(graceful: true)
            timer?.cancel()
            timer = nil
        }
        q.asyncAfter(deadline: .now() + 1) { self.session.invalidateAndCancel() }
    }

    // MARK: For subclasses (call on q)

    func markReady() {
        guard !ready, task != nil else { return }
        ready = true
        failures = 0
        let pending = backlog
        backlog.removeAll()
        for p in pending { send(encodeAudio(p)) }
        status("\(name) connected", error: false)
    }

    func emitPartial(_ text: String, _ language: String?) {
        DispatchQueue.main.async { self.delegate?.sttPartial(text, language: language) }
    }

    func emitFinal(_ text: String, _ language: String?) {
        DispatchQueue.main.async { self.delegate?.sttFinal(text, language: language) }
    }

    func emitLanguage(_ language: String) {
        DispatchQueue.main.async { self.delegate?.sttLanguage(language) }
    }

    func status(_ text: String, error: Bool) {
        DispatchQueue.main.async { self.delegate?.sttStatus(text, isError: error) }
    }

    /// Stop retrying for a while and tell the user (bad key, quota, plan).
    func fatal(_ message: String) {
        status(message, error: true)
        blockedUntil = Date().addingTimeInterval(30)
        backlog.removeAll()
        closeSocket(graceful: false)
    }

    /// Graceful: send the end message and keep reading for 0.5 s so the last final
    /// (the line still in flight when you hit Stop) still arrives.
    func closeSocket(graceful: Bool) {
        guard let t = task else { return }
        let gen = generation
        if graceful, ready, let m = closeMessage() {
            t.send(.string(m)) { _ in }
        }
        task = nil
        ready = false
        if graceful {
            q.asyncAfter(deadline: .now() + 0.5) {
                t.cancel(with: .normalClosure, reason: nil)
                if self.generation == gen { self.generation += 1 }
            }
        } else {
            generation += 1
            t.cancel(with: .normalClosure, reason: nil)
        }
    }

    // MARK: Private

    private func connect() {
        guard Date() >= blockedUntil else { return }
        guard let req = makeRequest() else {
            fatal("\(name): add your API key in Settings")
            return
        }
        generation += 1
        let gen = generation
        ready = false
        openedAt = Date()
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 4 * 1024 * 1024
        task = t
        t.resume()
        receive(t, gen)
        status("Connecting to \(name)…", error: false)
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            guard let self = self else { return }
            self.q.async {
                guard gen == self.generation else { return }
                switch result {
                case .success(let message):
                    var text: String?
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(data: d, encoding: .utf8)
                    @unknown default: text = nil
                    }
                    if let text = text,
                       let data = text.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        self.handle(obj)
                    }
                    if gen == self.generation { self.receive(t, gen) }
                case .failure(let error):
                    self.ended(t, error: error)
                }
            }
        }
    }

    private func ended(_ t: URLSessionWebSocketTask, error: Error) {
        let code = t.closeCode.rawValue
        let reason = t.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let http = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        if let current = task, current !== t { return }   // an older socket; a newer one is live
        let wasOpen = task != nil
        task = nil
        ready = false
        generation += 1
        if isShutDown || !wasOpen { return }               // we closed it on purpose

        if http == 401 || http == 403 {
            fatal("\(name) rejected the API key (HTTP \(http)). Check it in Settings.")
            return
        }
        if fatalCloseCodes().contains(code) {
            fatal("\(name) closed the connection (\(code))\(reason.isEmpty ? "" : ": \(reason)"). Check the key, quota or plan.")
            return
        }
        failures += 1
        if Date().timeIntervalSince(lastAudio) < 3 {
            if failures >= 4 {
                status("Can't reach \(name): \(error.localizedDescription)", error: true)
            } else {
                status("\(name) reconnecting…", error: false)
            }
            let delay = min(10.0, pow(2.0, Double(failures - 1)))
            blockedUntil = Date().addingTimeInterval(delay - 0.05)   // incoming chunks wait in the backlog
            q.asyncAfter(deadline: .now() + delay) {
                if self.task == nil && !self.isShutDown && Date().timeIntervalSince(self.lastAudio) < 5 { self.connect() }
            }
        } else {
            status("Waiting for speech", error: false)
        }
    }

    private func send(_ s: String) {
        guard let t = task else { return }
        lastSend = Date()
        t.send(.string(s)) { [weak self] error in
            guard let self = self, let error = error else { return }
            self.q.async {
                if t === self.task { self.status("\(self.name): \(error.localizedDescription)", error: true) }
            }
        }
    }

    private func tick() {
        guard task != nil else { return }
        if Date().timeIntervalSince(lastAudio) > idleSeconds {
            closeSocket(graceful: true)
            status("Waiting for speech", error: false)
            return
        }
        if !ready && Date().timeIntervalSince(openedAt) > 4 {
            markReady()   // no session-start event seen; send anyway
        }
        if ready, Date().timeIntervalSince(lastSend) > 5, let k = keepAliveMessage() {
            send(k)
        }
    }
}

// MARK: - Sarvam (saaras:v3-realtime)

/// Indian languages (22 + English), auto language detection, true partials.
/// mode "transcribe" returns the original script; "translate" returns English finals.
final class SarvamEngine: WebSocketEngine {
    let language: String
    let mode: String

    init(language: String, mode: String) {
        self.language = language
        self.mode = mode
        super.init()
    }

    override var name: String { "Sarvam" }

    override func makeRequest() -> URLRequest? {
        let key = KeyStore.shared["sarvam"]
        guard !key.isEmpty, var c = URLComponents(string: "wss://api.sarvam.ai/speech-to-text-realtime/ws") else { return nil }
        let lc = language == "auto" ? "auto" : Languages.sarvamCode(language, forTranslate: false)
        c.queryItems = [
            URLQueryItem(name: "language_code", value: lc),
            URLQueryItem(name: "model", value: "saaras:v3-realtime"),
            URLQueryItem(name: "stream_type", value: "balanced"),
            URLQueryItem(name: "mode", value: mode),
            URLQueryItem(name: "endpointing", value: "vad"),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "silence_duration_ms", value: "350"),
        ]
        guard let url = c.url else { return nil }
        var r = URLRequest(url: url)
        r.setValue(key, forHTTPHeaderField: "API-SUBSCRIPTION-KEY")
        return r
    }

    override func encodeAudio(_ pcm: Data) -> String {
        "{\"event\":\"audio_input\",\"audio\":\"\(pcm.base64EncodedString())\"}"
    }

    override func keepAliveMessage() -> String? { "{\"event\":\"ping\"}" }
    override func closeMessage() -> String? { "{\"event\":\"end\"}" }

    override func handle(_ obj: [String: Any]) {
        let event = obj["event"] as? String ?? ""
        switch event {
        case "session.begin":
            markReady()
        case "transcript.partial":
            if let t = obj["text"] as? String { emitPartial(t, obj["language"] as? String) }
        case "transcript.final":
            if let t = obj["text"] as? String { emitFinal(t, obj["language"] as? String) }
        case "error":
            let msg = obj["message"] as? String ?? "error"
            let code = obj["code"].map { "\($0)" } ?? ""
            if obj["is_fatal"] as? Bool == true {
                fatal("Sarvam: \(msg) \(code)")
            } else {
                status("Sarvam: \(msg)", error: true)
            }
        default:
            break
        }
    }
}

// MARK: - ElevenLabs Scribe v2 Realtime

/// 90+ languages with language detection. Commits on its own VAD.
final class ScribeEngine: WebSocketEngine {
    let languageCode: String?
    let filterMusic: Bool
    private var lastFinal = ""
    private var lastFinalAt = Date.distantPast

    init(language: String?, filterMusic: Bool) {
        self.languageCode = language
        self.filterMusic = filterMusic
        super.init()
    }

    override var name: String { "ElevenLabs Scribe" }

    override func makeRequest() -> URLRequest? {
        let key = KeyStore.shared["elevenlabs"]
        guard !key.isEmpty, var c = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime") else { return nil }
        var items = [
            URLQueryItem(name: "model_id", value: "scribe_v2_realtime"),
            URLQueryItem(name: "audio_format", value: "pcm_16000"),
            URLQueryItem(name: "commit_strategy", value: "vad"),
            URLQueryItem(name: "vad_silence_threshold_secs", value: "0.35"),
            URLQueryItem(name: "include_timestamps", value: "true"),
            URLQueryItem(name: "include_language_detection", value: "true"),
        ]
        if filterMusic { items.append(URLQueryItem(name: "filter_background_audio", value: "true")) }
        if let lc = languageCode { items.append(URLQueryItem(name: "language_code", value: lc)) }
        c.queryItems = items
        guard let url = c.url else { return nil }
        var r = URLRequest(url: url)
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        return r
    }

    override func encodeAudio(_ pcm: Data) -> String {
        "{\"message_type\":\"input_audio_chunk\",\"audio_base_64\":\"\(pcm.base64EncodedString())\",\"commit\":false,\"sample_rate\":16000}"
    }

    override func handle(_ obj: [String: Any]) {
        let type = obj["message_type"] as? String ?? ""
        switch type {
        case "session_started":
            markReady()
        case "partial_transcript":
            if let t = obj["text"] as? String { emitPartial(t, nil) }
        case "committed_transcript_with_timestamps":
            // The one that carries language_code: this is the final we use.
            let t = (obj["text"] as? String ?? "").trimmed
            guard !t.isEmpty else { return }
            if t == lastFinal && Date().timeIntervalSince(lastFinalAt) < 3 {
                if let lang = obj["language_code"] as? String { emitLanguage(lang) }
                return
            }
            lastFinal = t
            lastFinalAt = Date()
            emitFinal(t, obj["language_code"] as? String)
        case "committed_transcript":
            // Plain commit has no language. Wait briefly for the timestamped copy;
            // use this one only if that never comes.
            let t = (obj["text"] as? String ?? "").trimmed
            guard !t.isEmpty else { return }
            q.asyncAfter(deadline: .now() + 1.0) {
                guard !(t == self.lastFinal && Date().timeIntervalSince(self.lastFinalAt) < 4) else { return }
                self.lastFinal = t
                self.lastFinalAt = Date()
                self.emitFinal(t, nil)
            }
        case "session_time_limit_exceeded":
            closeSocket(graceful: false)   // the next chunk reconnects
        case "auth_error", "quota_exceeded", "unaccepted_terms":
            fatal("Scribe: \(type.replacingOccurrences(of: "_", with: " ")) — \(obj["error"] as? String ?? "")")
        case "warning", "insufficient_audio_activity", "committed_transcript_entities":
            break
        default:
            if type.hasSuffix("error") || ["rate_limited", "queue_overflow", "resource_exhausted", "invalid_request",
                                           "chunk_size_exceeded", "commit_throttled"].contains(type) {
                status("Scribe: \(type.replacingOccurrences(of: "_", with: " ")) \(obj["error"] as? String ?? "")", error: true)
            }
        }
    }
}
