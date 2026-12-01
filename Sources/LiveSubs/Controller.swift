import AppKit
import AVFoundation
import Combine
import Foundation
import TapCapture
import UniformTypeIdentifiers

/// Wires the chain together: tap → pipeline (gate) → STT engine → transcript → translation.
final class Controller: ObservableObject, STTEngineDelegate {
    static let shared = Controller()

    let prefs = Prefs.shared
    let store = TranscriptStore()
    private let translator = Translator()
    private let pipeline = AudioPipeline()
    private var engine: WebSocketEngine?
    private var cancellables = Set<AnyCancellable>()
    private var draftInFlight = false
    private var lastDraftAt = Date.distantPast
    private var lastDraftText = ""

    @Published private(set) var listening = false
    @Published private(set) var level: Float = -120
    @Published private(set) var gateOpen = false
    @Published private(set) var status = "Paused"
    @Published private(set) var statusIsError = false
    @Published private(set) var tappedDevice = ""

    private init() {
        pipeline.onLevel = { [weak self] db, open in
            DispatchQueue.main.async {
                guard let self = self, self.listening else { return }
                if abs(self.level - db) >= 1 { self.level = db }
                if self.gateOpen != open { self.gateOpen = open }
            }
        }
        // Subtitle-style: after a few seconds with no new speech, old lines leave the strip.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self, self.prefs.clearAfter > 0, self.store.partial == nil,
                  self.store.hasVisibleFinals,
                  Date().timeIntervalSince(self.store.lastActivity) > Double(self.prefs.clearAfter) else { return }
            self.store.clearDisplay()
        }
        prefs.$gateDB
            .sink { [weak self] v in self?.pipeline.gateDB = Float(v) }
            .store(in: &cancellables)
        TapCapture.observeDefaultOutputChanges { [weak self] in
            guard let self = self, self.listening, self.prefs.systemOn, self.prefs.deviceUID.isEmpty else { return }
            self.start()   // follow the new default output
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.listening else { return }
            self.start()   // taps can come back silent after sleep; rebuild them
        }
    }

    // MARK: Listening

    func toggle() {
        if listening { stop() } else { start() }
    }

    func start() {
        stop()
        let systemUID: String? = prefs.systemOn ? prefs.deviceUID : nil
        let micUID: String? = prefs.micUID == "off" ? nil : prefs.micUID
        guard systemUID != nil || micUID != nil else {
            setStatus("Nothing to listen to: turn on System Audio or a microphone in Listen To", error: true)
            return
        }
        if micUID != nil {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                setStatus("Waiting for microphone permission…", error: false)
                AVCaptureDevice.requestAccess(for: .audio) { _ in
                    DispatchQueue.main.async { self.start() }
                }
                return
            case .denied, .restricted:
                setStatus("Microphone is blocked: System Settings → Privacy & Security → Microphone → LiveSubs", error: true)
                return
            default:
                break
            }
        }

        let eng = makeEngine()
        eng.delegate = self
        engine = eng
        pipeline.gateDB = Float(prefs.gateDB)
        pipeline.onChunk = { data in eng.sendAudio(data) }
        do {
            try pipeline.start(systemUID: systemUID, micUID: micUID)
            tappedDevice = pipeline.deviceName
            listening = true
            if store.finals.isEmpty { store.sessionStart = Date() }
            setStatus("Waiting for speech", error: false)
        } catch {
            pipeline.onChunk = nil
            engine?.shutdown()
            engine = nil
            setStatus(error.localizedDescription, error: true)
        }
    }

    func stop() {
        pipeline.stop()
        pipeline.onChunk = nil
        engine?.shutdown()
        engine = nil
        listening = false
        gateOpen = false
        level = -120
        setStatus("Paused", error: false)
    }

    func restartIfListening() {
        if listening { start() }
    }

    private func makeEngine() -> WebSocketEngine {
        if prefs.engine == "scribe" {
            return ScribeEngine(language: prefs.language == "auto" ? nil : prefs.language,
                                filterMusic: prefs.filterMusic)
        }
        return SarvamEngine(language: prefs.language, mode: prefs.sarvamMode)
    }

    func reportStatus(_ text: String, error: Bool) { setStatus(text, error: error) }

    private func setStatus(_ text: String, error: Bool) {
        status = text
        statusIsError = error
    }

    // MARK: STTEngineDelegate (main thread)

    func sttPartial(_ text: String, language: String?) {
        guard listening else { return }
        store.setPartial(text, language: Languages.normalize(language))
        if statusIsError { setStatus("Listening", error: false) }
        maybeDraft()
    }

    /// Live English: translate the partial at most ~once a second while it grows,
    /// one request at a time. The final translation replaces the draft when the line commits.
    private func maybeDraft() {
        guard prefs.liveDrafts, prefs.showEnglish, !draftInFlight, let p = store.partial else { return }
        let t = p.original
        guard t != lastDraftText, t.split(separator: " ").count >= 2,
              Date().timeIntervalSince(lastDraftAt) >= 0.8 else { return }
        let hint = prefs.language == "auto" ? store.finals.last?.language : prefs.language
        let lang = p.language ?? hint
        let needs: Bool
        if let lang = lang { needs = lang != "en" } else { needs = Romanizer.containsNonLatinLetters(t) }
        guard needs else { return }
        draftInFlight = true
        lastDraftAt = Date()
        lastDraftText = t
        let id = p.id
        translator.translate(t, language: lang) { [weak self] english in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.draftInFlight = false
                if let e = english { self.store.setPartialEnglish(id, e) }
            }
        }
    }

    func sttFinal(_ text: String, language: String?) {
        let hint = prefs.language == "auto" ? nil : prefs.language
        let lang = Languages.normalize(language) ?? store.partial?.language ?? hint
        let t = text.trimmed
        lastDraftText = ""

        // Sarvam "English only": the final is already English; the last partial is the original.
        if engine is SarvamEngine && prefs.sarvamMode == "translate" {
            let original = store.partial?.original ?? ""
            let id = store.commit(original: original.isEmpty ? t : original, english: t, language: lang, translating: false)
            if let id = id, !original.isEmpty { sarvamRomanize(id, original, lang) }
            return
        }

        let needs: Bool
        if let lang = lang { needs = lang != "en" } else { needs = Romanizer.containsNonLatinLetters(t) }
        guard let id = store.commit(original: t, english: nil, language: lang, translating: needs) else { return }
        sarvamRomanize(id, t, lang)   // runs alongside the translation, so the English isn't delayed
        if needs {
            translator.translate(t, language: lang) { [weak self] english in
                DispatchQueue.main.async { self?.store.setEnglish(id, english) }
            }
        }
    }

    /// Optional: replace the local romanization of a finished line with Sarvam's
    /// (better on names, loanwords and Hinglish). The local one shows instantly meanwhile.
    private func sarvamRomanize(_ id: UUID, _ text: String, _ lang: String?) {
        guard prefs.sarvamRoman, prefs.showRoman, Romanizer.containsIndic(text),
              let lang = lang, Languages.sarvamRomanizable.contains(lang) else { return }
        translator.sarvamRomanize(text, language: lang) { [weak self] roman in
            DispatchQueue.main.async { self?.store.setRoman(id, roman) }
        }
    }

    /// A late language tag. If it shows the last line wasn't English and nothing is
    /// translating it yet (e.g. Spanish arrived without a language), translate it now.
    func sttLanguage(_ language: String) {
        guard let l = Languages.normalize(language), let last = store.finals.last else { return }
        store.setLastLanguage(l)
        guard l != "en", last.english == nil, !last.translating else { return }
        let id = last.id
        store.markTranslating(id)
        translator.translate(last.original, language: l) { [weak self] english in
            DispatchQueue.main.async { self?.store.setEnglish(id, english) }
        }
    }

    func sttStatus(_ text: String, isError: Bool) {
        guard listening else { return }
        setStatus(text, error: isError)
    }

    // MARK: Transcript

    func copyTranscript() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.plainText(), forType: .string)
    }

    func saveSRT() {
        let panel = NSSavePanel()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        panel.nameFieldStringValue = "LiveSubs \(f.string(from: Date())).srt"
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            try? store.srt().write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func clearTranscript() { store.clear() }
}
