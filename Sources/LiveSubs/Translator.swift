import Foundation

/// Text → English. Tries, in order: Sarvam (Indian languages), Google Translate, Claude.
/// Each is used only if its key is set; a failure falls through to the next.
final class Translator {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    typealias Step = (@escaping (String?) -> Void) -> Void

    /// Completion runs on a background queue.
    func translate(_ text: String, language: String?, completion: @escaping (String?) -> Void) {
        let t = text.trimmed
        guard !t.isEmpty else { completion(nil); return }
        let keys = KeyStore.shared
        let iso = Languages.normalize(language)
        let indic = Romanizer.containsIndic(t) || (iso.map { Languages.indic.contains($0) } ?? false)
        let claudeModel = Prefs.shared.anthropicModel.trimmed

        var steps: [Step] = []
        if indic && !keys["sarvam"].isEmpty {
            steps.append { done in self.sarvam(t, iso: iso, done) }
        }
        if !keys["google"].isEmpty {
            steps.append { done in self.google(t, done) }
        }
        if !keys["anthropic"].isEmpty {
            steps.append { done in self.claude(t, model: claudeModel.isEmpty ? "claude-haiku-5-5" : claudeModel, done) }
        }
        run(steps, completion)
    }

    private func run(_ steps: [Step], _ completion: @escaping (String?) -> Void) {
        guard let first = steps.first else { completion(nil); return }
        first { result in
            if let r = result?.trimmed, !r.isEmpty {
                completion(r)
            } else {
                self.run(Array(steps.dropFirst()), completion)
            }
        }
    }

    /// Sarvam transliterate → Latin script (en-IN). Completion runs on a background queue; nil on failure.
    func sarvamRomanize(_ text: String, language iso: String, completion: @escaping (String?) -> Void) {
        let key = KeyStore.shared["sarvam"]
        guard !key.isEmpty, Languages.sarvamRomanizable.contains(iso) else { completion(nil); return }
        let body: [String: Any] = [
            "input": String(text.prefix(1000)),
            "source_language_code": Languages.sarvamCode(iso, forTranslate: true),
            "target_language_code": "en-IN",
        ]
        post("https://api.sarvam.ai/transliterate", headers: ["api-subscription-key": key], body: body) { obj in
            completion(obj?["transliterated_text"] as? String)
        }
    }

    // MARK: Providers

    private func sarvam(_ text: String, iso: String?, _ done: @escaping (String?) -> Void) {
        var model = "mayura:v1"
        var source = "auto"
        var input = String(text.prefix(1000))
        if let iso = iso, Languages.indic.contains(iso) {
            model = "sarvam-translate:v1"
            source = Languages.sarvamCode(iso, forTranslate: true)
            input = String(text.prefix(2000))
        }
        let body: [String: Any] = [
            "input": input,
            "source_language_code": source,
            "target_language_code": "en-IN",
            "model": model,
        ]
        post("https://api.sarvam.ai/translate", headers: ["api-subscription-key": KeyStore.shared["sarvam"]], body: body) { obj in
            done(obj?["translated_text"] as? String)
        }
    }

    private func google(_ text: String, _ done: @escaping (String?) -> Void) {
        let key = KeyStore.shared["google"]
        let url = "https://translation.googleapis.com/language/translate/v2?key=" +
            (key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)
        let body: [String: Any] = ["q": text, "target": "en", "format": "text"]
        post(url, headers: [:], body: body) { obj in
            let data = obj?["data"] as? [String: Any]
            let list = data?["translations"] as? [[String: Any]]
            done(list?.first?["translatedText"] as? String)
        }
    }

    private func claude(_ text: String, model: String, _ done: @escaping (String?) -> Void) {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 600,
            "system": "You translate live speech captions into natural, fluent English. Reply with the English translation only: no quotes, notes, romanization or commentary. If the text is already English, repeat it unchanged.",
            "messages": [["role": "user", "content": text]],
        ]
        let headers = ["x-api-key": KeyStore.shared["anthropic"], "anthropic-version": "2023-06-01"]
        post("https://api.anthropic.com/v1/messages", headers: headers, body: body) { obj in
            let content = obj?["content"] as? [[String: Any]]
            let text = content?.compactMap { $0["text"] as? String }.joined()
            done(text)
        }
    }

    private func post(_ urlString: String, headers: [String: String], body: [String: Any],
                      completion: @escaping ([String: Any]?) -> Void) {
        guard let url = URL(string: urlString),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { completion(nil); return }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = payload
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: r) { data, response, error in
            guard error == nil, let data = data else { completion(nil); return }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                NSLog("LiveSubs: translation HTTP %ld from %@: %@", http.statusCode, url.host ?? "", String(data: data, encoding: .utf8) ?? "")
                completion(nil)
                return
            }
            completion((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
        }.resume()
    }
}
