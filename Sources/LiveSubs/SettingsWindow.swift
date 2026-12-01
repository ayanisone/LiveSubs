import AppKit
import SwiftUI

final class SettingsWindowController {
    private var window: NSWindow?

    func show(controller: Controller, on screen: NSScreen? = nil) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(prefs: controller.prefs, controller: controller))
            let w = NSWindow(contentViewController: host)
            w.title = "LiveSubs Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let screen = screen, let w = window {
            let f = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: (f.midX - w.frame.width / 2).rounded(), y: (f.midY - w.frame.height / 2).rounded()))
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var controller: Controller

    @State private var sarvam = KeyStore.shared["sarvam"]
    @State private var eleven = KeyStore.shared["elevenlabs"]
    @State private var google = KeyStore.shared["google"]
    @State private var anthropic = KeyStore.shared["anthropic"]
    @State private var saved = false

    var body: some View {
        Form {
            Section("API keys") {
                SecureField("Sarvam (Indian languages)", text: $sarvam)
                SecureField("ElevenLabs (Scribe, 90+ languages)", text: $eleven)
                SecureField("Google Translate (optional)", text: $google)
                SecureField("Anthropic (optional, Claude translation)", text: $anthropic)
                TextField("Claude model", text: $prefs.anthropicModel)
                HStack {
                    Button("Save and Start Listening") { save() }
                        .keyboardShortcut(.defaultAction)
                    if saved { Text("Saved").foregroundColor(.secondary) }
                }
                Text("Keys stay on this Mac in ~/Library/Application Support/LiveSubs/keys.json, readable only by your user. Translation tries Sarvam first for Indian languages, then Google, then Claude.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Gate") {
                Slider(value: $prefs.gateDB, in: -70 ... -20, step: 1) {
                    Text("Threshold")
                }
                Text("Threshold \(Int(prefs.gateDB)) dBFS  ·  input now \(controller.listening ? "\(Int(controller.level)) dBFS" : "—")")
                    .font(.caption)
                    .monospacedDigit()
                Text("Audio under the threshold isn't sent, so silence isn't billed. Set it just under your quietest dialogue.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Captions") {
                Picker("Background", selection: $prefs.stripStyle) {
                    Text("Glass").tag("glass")
                    Text("Dark").tag("dark")
                    Text("Clear").tag("clear")
                }
                .pickerStyle(.segmented)
                Slider(value: $prefs.fontSize, in: 14 ... 48, step: 1) {
                    Text("Text size")
                }
                Stepper("Lines on screen: \(prefs.maxLines)", value: $prefs.maxLines, in: 1 ... 6)
                Stepper(prefs.clearAfter == 0 ? "Clear the strip after silence: never"
                                              : "Clear the strip after \(prefs.clearAfter) s of silence",
                        value: $prefs.clearAfter, in: 0 ... 30)
                Toggle("Live English drafts (English ~1 s behind speech; more translation calls)", isOn: $prefs.liveDrafts)
                Toggle("Sarvam romanization on finished lines (more accurate names; Sarvam key, small extra cost)", isOn: $prefs.sarvamRoman)
                Toggle("Ignore background music (Scribe; may add a little latency)", isOn: $prefs.filterMusic)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)   // a grouped Form has no height of its own; without this the window collapses
    }

    private func save() {
        let k = KeyStore.shared
        k.set("sarvam", sarvam)
        k.set("elevenlabs", eleven)
        k.set("google", google)
        k.set("anthropic", anthropic)
        if prefs.engine == "sarvam" && sarvam.trimmed.isEmpty && !eleven.trimmed.isEmpty { prefs.engine = "scribe" }
        if prefs.engine == "scribe" && eleven.trimmed.isEmpty && !sarvam.trimmed.isEmpty { prefs.engine = "sarvam" }
        saved = true
        controller.start()
    }
}
