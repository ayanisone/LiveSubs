import AppKit
import Carbon
import Combine
import ServiceManagement
import TapCapture

/// NSMenuItem that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, on: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = on ? .on : .off
    }

    required init(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func fire() { handler() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let controller = Controller.shared
    private var captions: CaptionWindowController!
    private let settings = SettingsWindowController()
    private var updater: SelfUpdater!
    private var automation: Automation?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        updater = SelfUpdater()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        captions = CaptionWindowController(controller: controller)
        captions.applyClickThrough(controller.prefs.clickThrough)
        captions.onHide = { [weak self] in self?.setCaptionsVisible(false) }
        if controller.prefs.captionsVisible { captions.show() }

        Publishers.CombineLatest3(controller.$listening, controller.$gateOpen, controller.$statusIsError)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        updateIcon()

        HotKey.register(key: kVK_ANSI_L, id: 1) { [weak self] in self?.controller.toggle() }
        HotKey.register(key: kVK_ANSI_C, id: 2) { [weak self] in
            guard let self = self else { return }
            self.setCaptionsVisible(!self.controller.prefs.captionsVisible)
        }

        automation = Automation(Automation.Actions(
            start: { [weak self] in if self?.controller.listening == false { self?.controller.start() } },
            stop: { [weak self] in self?.controller.stop() },
            toggle: { [weak self] in self?.controller.toggle() },
            showCaptions: { [weak self] on in self?.setCaptionsVisible(on) },
            placeCaptions: { [weak self] rect in self?.captions.panel.setFrame(rect, display: true, animate: false) },
            styleCaptions: { [weak self] style in self?.controller.prefs.stripStyle = style },
            clearTranscript: { [weak self] in self?.controller.clearTranscript() },
            openSettings: { [weak self] screen in
                guard let self = self else { return }
                self.settings.show(controller: self.controller, on: screen)
            },
            closeSettings: { [weak self] in self?.settings.close() },
            openMenu: { [weak self] seconds, screen in self?.openMenu(closingAfter: seconds, on: screen) }
        ))

        let keys = KeyStore.shared
        let p = controller.prefs
        if p.engine == "sarvam" && keys["sarvam"].isEmpty && !keys["elevenlabs"].isEmpty { p.engine = "scribe" }
        if p.engine == "scribe" && keys["elevenlabs"].isEmpty && !keys["sarvam"].isEmpty { p.engine = "sarvam" }
        if keys["sarvam"].isEmpty && keys["elevenlabs"].isEmpty {
            settings.show(controller: controller)
        } else {
            controller.start()
        }
    }

    /// Closing the caption strip or Settings never quits LiveSubs; it lives in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    private func updateIcon() {
        let symbol: String
        if controller.statusIsError {
            symbol = "exclamationmark.bubble"
        } else if controller.listening && controller.gateOpen {
            symbol = "captions.bubble.fill"
        } else {
            symbol = "captions.bubble"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "LiveSubs")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !controller.listening
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        buildMenu()
    }

    private func buildMenu() {
        menu.removeAllItems()
        let c = controller
        let p = c.prefs

        menu.addItem(info(c.listening ? "Listening to \(c.tappedDevice)" : "Paused"))
        if c.listening || c.statusIsError {
            menu.addItem(info((c.statusIsError ? "⚠︎ " : "") + c.status))
        }
        if c.listening {
            menu.addItem(info("Input \(Int(c.level)) dBFS  ·  gate \(c.gateOpen ? "open" : "closed")"))
        }
        menu.addItem(.separator())

        let toggle = ActionItem(c.listening ? "Stop Listening" : "Start Listening") { [weak self] in
            self?.controller.toggle()
        }
        toggle.keyEquivalent = "l"
        toggle.keyEquivalentModifierMask = [.option, .shift]
        menu.addItem(toggle)
        let captionsItem = ActionItem(p.captionsVisible ? "Hide Captions" : "Show Captions") { [weak self] in
            self?.setCaptionsVisible(!p.captionsVisible)
        }
        captionsItem.keyEquivalent = "c"
        captionsItem.keyEquivalentModifierMask = [.option, .shift]
        menu.addItem(captionsItem)
        menu.addItem(ActionItem("Click-Through Captions", on: p.clickThrough) { [weak self] in
            p.clickThrough.toggle()
            self?.captions.applyClickThrough(p.clickThrough)
        })
        menu.addItem(.separator())

        menu.addItem(submenu("Engine", [
            ActionItem("Sarvam: Indian languages", on: p.engine == "sarvam") { [weak self] in
                p.engine = "sarvam"; self?.controller.restartIfListening()
            },
            ActionItem("ElevenLabs Scribe: 90+ languages", on: p.engine == "scribe") { [weak self] in
                p.engine = "scribe"; self?.controller.restartIfListening()
            },
        ]))
        if p.engine == "sarvam" {
            menu.addItem(submenu("Sarvam Output", [
                ActionItem("Original + Romanized + English", on: p.sarvamMode == "transcribe") { [weak self] in
                    p.sarvamMode = "transcribe"; self?.controller.restartIfListening()
                },
                ActionItem("English Only (fastest)", on: p.sarvamMode == "translate") { [weak self] in
                    p.sarvamMode = "translate"; self?.controller.restartIfListening()
                },
            ]))
        }
        menu.addItem(submenu("Spoken Language", Languages.options.map { option in
            ActionItem(option.name, on: p.language == option.code) { [weak self] in
                p.language = option.code; self?.controller.restartIfListening()
            }
        }))

        // Listen To: system audio (on/off + which output) and a microphone (off/default/device).
        // Both on = summed, e.g. a call: their voices from the system, yours from the mic.
        var sources: [NSMenuItem] = [
            ActionItem("System Audio", on: p.systemOn) { [weak self] in
                p.systemOn.toggle(); self?.controller.restartIfListening()
            },
        ]
        let outs: [(String, String)] = [("System Output (follows default)", "")]
            + TapCapture.outputDevices.map { d -> (String, String) in (d.name + (d.isDefault ? "  (current default)" : ""), d.uid) }
        for (title, uid) in outs {
            let item = ActionItem(title, on: p.systemOn && p.deviceUID == uid) { [weak self] in
                p.systemOn = true; p.deviceUID = uid; self?.controller.restartIfListening()
            }
            item.indentationLevel = 1
            sources.append(item)
        }
        sources.append(.separator())
        sources.append(info("Microphone"))
        let mics: [(String, String)] = [("Off", "off"), ("Default Input", "")]
            + TapCapture.inputDevices.map { d -> (String, String) in (d.name + (d.isDefault ? "  (current default)" : ""), d.uid) }
        for (title, uid) in mics {
            let item = ActionItem(title, on: p.micUID == uid) { [weak self] in
                p.micUID = uid; self?.controller.restartIfListening()
            }
            item.indentationLevel = 1
            sources.append(item)
        }
        menu.addItem(submenu("Listen To", sources))

        menu.addItem(submenu("Show", [
            ActionItem("Original Script", on: p.showOriginal) { p.showOriginal.toggle() },
            ActionItem("Romanized", on: p.showRoman) { p.showRoman.toggle() },
            ActionItem("English", on: p.showEnglish) { p.showEnglish.toggle() },
            .separator(),
            ActionItem("Glass Background", on: p.stripStyle == "glass") { p.stripStyle = "glass" },
            ActionItem("Dark Background", on: p.stripStyle == "dark") { p.stripStyle = "dark" },
            ActionItem("Clear Background", on: p.stripStyle == "clear") { p.stripStyle = "clear" },
        ]))
        menu.addItem(.separator())

        menu.addItem(ActionItem("Copy Transcript") { [weak self] in self?.controller.copyTranscript() })
        menu.addItem(ActionItem("Save Transcript as SRT…") { [weak self] in self?.controller.saveSRT() })
        menu.addItem(ActionItem("Clear Transcript") { [weak self] in self?.controller.clearTranscript() })
        menu.addItem(.separator())

        let loginOn = SMAppService.mainApp.status == .enabled
        menu.addItem(ActionItem("Open at Login", on: loginOn) { [weak self] in
            do {
                if loginOn { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
            } catch {
                self?.controller.reportStatus("Couldn't change Open at Login: \(error.localizedDescription)", error: true)
            }
        })
        let settingsItem = ActionItem("Settings…") { [weak self] in
            guard let self = self else { return }
            self.settings.show(controller: self.controller)
        }
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        if updater.canRebuild {
            menu.addItem(ActionItem("Rebuild from Source") { [weak self] in self?.updater.rebuild() })
        }
        let quit = ActionItem("Quit LiveSubs") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    /// Open the menu bar menu as if clicked, and close it again after `seconds` (for automation).
    private func openMenu(closingAfter seconds: TimeInterval, on screen: NSScreen? = nil) {
        let timer = Timer(timeInterval: max(0.5, seconds), repeats: false) { [weak self] _ in
            self?.menu.cancelTracking()
        }
        RunLoop.main.add(timer, forMode: .common)   // fires while the menu is tracking
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let screen = screen {
                // The same menu, popped up near that screen's top-right corner.
                let f = screen.visibleFrame
                _ = self.menu.popUp(positioning: nil, at: NSPoint(x: f.maxX - 360, y: f.maxY - 12), in: nil)
            } else {
                self.statusItem.button?.performClick(nil)
            }
        }
    }

    private func setCaptionsVisible(_ on: Bool) {
        controller.prefs.captionsVisible = on
        if on { captions.show() } else { captions.hide() }
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        for i in items { sub.addItem(i) }
        item.submenu = sub
        return item
    }
}
