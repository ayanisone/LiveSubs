import AppKit
import Combine
import SwiftUI

/// Floating caption strip: stays above other windows and full-screen video, on every Space,
/// never steals focus from your DAW or player. Drag it anywhere; its position is remembered.
final class CaptionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class DragHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Clickable even though the caption panel never becomes the key window.
final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Root of the strip; fades the hide button in while the pointer is over it.
final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

final class CaptionWindowController: NSObject {
    let panel: CaptionPanel
    /// Called when the strip's hide button is clicked (the app keeps running in the menu bar).
    var onHide: (() -> Void)?
    private let hideButton: FirstClickButton
    private let container = HoverView()
    private let effect = NSVisualEffectView()
    private var cancellables = Set<AnyCancellable>()

    init(controller: Controller) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(860, screen.width * 0.7)
        let height: CGFloat = 200
        let rect = NSRect(x: screen.midX - width / 2, y: screen.minY + 70, width: width, height: height)

        // A titled window with an invisible title bar: looks borderless, but macOS gives it
        // real edge-and-corner resizing (a .borderless window can't be resized by dragging).
        panel = CaptionPanel(contentRect: rect,
                             styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Hide captions")
            ?? NSImage(size: NSSize(width: 16, height: 16))
        hideButton = FirstClickButton(image: image, target: nil, action: nil)
        super.init()

        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 320, height: 90)

        // Root: rounded, clipped. Glass = a blur behind the window; Dark = a solid tint;
        // Clear = text only, like film subtitles.
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.masksToBounds = true
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(effect)

        let host = DragHostingView(rootView: CaptionView(controller: controller,
                                                         store: controller.store,
                                                         prefs: controller.prefs))
        host.translatesAutoresizingMaskIntoConstraints = false
        // Don't let the text's height become the window's min/ideal size: you set the size,
        // and lines that don't fit scroll off the top (newest stays at the bottom).
        host.sizingOptions = []
        container.addSubview(host)

        // Hide button, top-left, shown on hover. Hides the strip; LiveSubs keeps running
        // in the menu bar, and Show Captions brings it back.
        hideButton.isBordered = false
        hideButton.imageScaling = .scaleProportionallyUpOrDown
        hideButton.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        hideButton.toolTip = "Hide captions (LiveSubs stays in the menu bar)"
        hideButton.target = self
        hideButton.action = #selector(hideClicked)
        hideButton.alphaValue = 0
        hideButton.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hideButton)

        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            effect.topAnchor.constraint(equalTo: container.topAnchor),
            effect.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hideButton.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            hideButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            hideButton.widthAnchor.constraint(equalToConstant: 16),
            hideButton.heightAnchor.constraint(equalToConstant: 16),
        ])
        container.onHover = { [weak self] inside in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                self?.hideButton.animator().alphaValue = inside ? 1 : 0
            }
        }
        panel.contentView = container
        controller.prefs.$stripStyle
            .receive(on: RunLoop.main)
            .sink { [weak self] style in self?.applyStyle(style) }
            .store(in: &cancellables)

        panel.setFrameAutosaveName("LiveSubsCaptionPanel")
        panel.setFrameUsingName("LiveSubsCaptionPanel")
    }

    @objc private func hideClicked() { onHide?() }

    private func applyStyle(_ style: String) {
        effect.isHidden = style != "glass"
        container.layer?.backgroundColor = style == "dark"
            ? NSColor.black.withAlphaComponent(0.62).cgColor
            : NSColor.clear.cgColor
        panel.hasShadow = style != "clear"
        panel.invalidateShadow()
    }

    var isVisible: Bool { panel.isVisible }
    func show() { panel.orderFrontRegardless() }
    func hide() { panel.orderOut(nil) }
    func applyClickThrough(_ on: Bool) { panel.ignoresMouseEvents = on }
}

struct CaptionView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var store: TranscriptStore
    @ObservedObject var prefs: Prefs

    var body: some View {
        let lines = store.visible(maxLines: prefs.maxLines)
        VStack(alignment: .leading, spacing: 12) {
            if lines.isEmpty {
                Text(placeholder)
                    .font(.system(size: CGFloat(prefs.fontSize) * 0.7, weight: .medium))
                    .foregroundColor(.white.opacity(0.5))
            } else {
                ForEach(lines) { line in
                    CaptionLineView(line: line, prefs: prefs)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .padding(.top, 12)
                .padding(.trailing, 12)
        }
        .ignoresSafeArea()   // the hidden title bar reserves ~28 pt at the top; use the whole strip
        .animation(.easeOut(duration: 0.18), value: lines.map { $0.id })
    }

    private var placeholder: String {
        if controller.statusIsError { return controller.status }
        if !controller.listening { return "Paused. Press ⌥⇧L or use the menu bar to start." }
        return controller.gateOpen ? "Listening…" : "Waiting for speech  ·  \(Int(controller.level)) dBFS"
    }

    private var dotColor: Color {
        if controller.statusIsError { return .red }
        if !controller.listening { return .gray.opacity(0.6) }
        return controller.gateOpen ? .green : .white.opacity(0.35)
    }
}

struct CaptionLineView: View {
    let line: CaptionLine
    @ObservedObject var prefs: Prefs

    var body: some View {
        let size = CGFloat(prefs.fontSize)
        let english = (line.english ?? "").trimmed
        let isLatin = !Romanizer.containsNonLatinLetters(line.original)
        let hasEnglish = !english.isEmpty && english.caseInsensitiveCompare(line.original) != .orderedSame
        let badge = (line.language ?? "").uppercased()
        let badgeText: Text = Text(badge.isEmpty ? "" : badge + "  ")
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundColor(.white.opacity(0.45))
        let originalText: Text = Text(line.original)
            .font(.system(size: size * 0.62))
            .foregroundColor(.white.opacity(0.7))

        VStack(alignment: .leading, spacing: 3) {
            if isLatin && !hasEnglish {
                // English (or already-Latin) speech: one big line.
                Text(line.original)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundColor(.white)
            } else {
                if prefs.showOriginal && !(isLatin && !prefs.showEnglish) {
                    badgeText + originalText
                }
                if prefs.showRoman && !isLatin && line.roman != line.original {
                    Text(line.roman)
                        .font(.system(size: size * 0.74, weight: .medium))
                        .foregroundColor(.white.opacity(0.88))
                }
                if prefs.showEnglish {
                    if hasEnglish {
                        Text(english)
                            .font(.system(size: size, weight: .semibold))
                            .foregroundColor(.white)
                    } else if line.translating {
                        Text("…")
                            .font(.system(size: size, weight: .semibold))
                            .foregroundColor(.white.opacity(0.4))
                    }
                }
            }
        }
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
        .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
        .opacity(line.isFinal ? 1 : 0.7)
    }
}
