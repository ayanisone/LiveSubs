import AppKit
import Foundation

/// Automation hooks: other apps, scripts and Shortcuts can drive LiveSubs by posting
/// distributed notifications. Each takes optional string values in userInfo.
///
///   com.livesubs.listening.start / .stop / .toggle
///   com.livesubs.captions.show / .hide
///   com.livesubs.captions.place     userInfo: screen ("builtin" | "main" | index), w, h, bottom (points)
///   com.livesubs.captions.style     userInfo: style ("glass" | "dark" | "clear")
///   com.livesubs.transcript.clear
///   com.livesubs.settings.open / .close  userInfo (open): screen
///   com.livesubs.menu.open           userInfo: seconds (closes itself after this long, default 6), screen
///                                    (with a screen, the menu opens near that screen's top-right corner)
///
/// From a shell, for example:
///   osascript -l JavaScript -e '$.NSDistributedNotificationCenter.defaultCenter
///     .postNotificationNameObjectUserInfoDeliverImmediately("com.livesubs.listening.toggle", $(), $(), true)'
final class Automation: NSObject {
    struct Actions {
        var start: () -> Void
        var stop: () -> Void
        var toggle: () -> Void
        var showCaptions: (Bool) -> Void
        var placeCaptions: (NSRect) -> Void
        var styleCaptions: (String) -> Void
        var clearTranscript: () -> Void
        var openSettings: (NSScreen?) -> Void
        var closeSettings: () -> Void
        var openMenu: (TimeInterval, NSScreen?) -> Void
    }

    private let actions: Actions
    private let names = [
        "com.livesubs.listening.start", "com.livesubs.listening.stop", "com.livesubs.listening.toggle",
        "com.livesubs.captions.show", "com.livesubs.captions.hide", "com.livesubs.captions.place",
        "com.livesubs.captions.style",
        "com.livesubs.transcript.clear", "com.livesubs.settings.open", "com.livesubs.settings.close",
        "com.livesubs.menu.open",
    ]

    init(_ actions: Actions) {
        self.actions = actions
        super.init()
        let center = DistributedNotificationCenter.default()
        for n in names {
            center.addObserver(self, selector: #selector(received(_:)), name: Notification.Name(n),
                               object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func received(_ note: Notification) {
        let info = note.userInfo ?? [:]
        func value(_ key: String) -> String? { info[key] as? String ?? (info[key].map { "\($0)" }) }
        DispatchQueue.main.async {
            switch note.name.rawValue {
            case "com.livesubs.listening.start": self.actions.start()
            case "com.livesubs.listening.stop": self.actions.stop()
            case "com.livesubs.listening.toggle": self.actions.toggle()
            case "com.livesubs.captions.show": self.actions.showCaptions(true)
            case "com.livesubs.captions.hide": self.actions.showCaptions(false)
            case "com.livesubs.captions.style":
                if let s = value("style"), ["glass", "dark", "clear"].contains(s) { self.actions.styleCaptions(s) }
            case "com.livesubs.transcript.clear": self.actions.clearTranscript()
            case "com.livesubs.settings.open": self.actions.openSettings(Automation.screen(value("screen")))
            case "com.livesubs.settings.close": self.actions.closeSettings()
            case "com.livesubs.menu.open":
                self.actions.openMenu(Double(value("seconds") ?? "") ?? 6, Automation.screen(value("screen")))
            case "com.livesubs.captions.place":
                if let rect = Automation.placement(screen: value("screen"), w: value("w"), h: value("h"), bottom: value("bottom")) {
                    self.actions.placeCaptions(rect)
                }
            default: break
            }
        }
    }

    /// "builtin", "main" or a screen index; nil when not given or not found.
    static func screen(_ name: String?) -> NSScreen? {
        guard let s = name?.lowercased() else { return nil }
        let screens = NSScreen.screens
        if s == "builtin" { return screens.first { $0.localizedName.localizedCaseInsensitiveContains("built-in") } }
        if s == "main" { return NSScreen.main }
        if let i = Int(s), i >= 0, i < screens.count { return screens[i] }
        return nil
    }

    /// A w×h rect centred horizontally on the chosen screen, `bottom` points above its visible bottom edge.
    static func placement(screen: String?, w: String?, h: String?, bottom: String?) -> NSRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        var target = NSScreen.main ?? screens[0]
        if let s = screen?.lowercased() {
            if s == "builtin", let b = screens.first(where: { $0.localizedName.localizedCaseInsensitiveContains("built-in") }) {
                target = b
            } else if let i = Int(s), i >= 0, i < screens.count {
                target = screens[i]
            }
        }
        let vf = target.visibleFrame
        let width = min(CGFloat(Double(w ?? "") ?? 860), vf.width - 40)
        let height = min(CGFloat(Double(h ?? "") ?? 200), vf.height - 40)
        let y = vf.minY + CGFloat(Double(bottom ?? "") ?? 70)
        return NSRect(x: (vf.midX - width / 2).rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }
}
