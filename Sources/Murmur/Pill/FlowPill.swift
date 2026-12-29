import AppKit
import MurmurCore
import SwiftUI

/// A nonactivating indicator. Only hands-free and recovery controls receive clicks.
@Observable
final class FlowPill {
    enum Phase: Equatable {
        case hidden
        case preview
        case listening(live: Bool)
        case transcribing
        case cancelled
        case failed
        case recoverable
        case copied
    }

    static let enabledKey = "showPill"

    private(set) var phase = Phase.hidden
    let meter: LevelMeter
    private(set) var handsFree = false
    private(set) var placement = PillPlacement.Position.bottom
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?
    @ObservationIgnored private var recoveryText: String?

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// The text box being dictated into, in AppKit coordinates.
    @ObservationIgnored private var field: CGRect?
    /// The panel appears once the text box has been looked up, so it doesn't jump there.
    @ObservationIgnored private var awaitingField: Task<Void, Never>?

    init(meter: LevelMeter) {
        self.meter = meter
    }

    var isEnabled: Bool {
        MurmurPreferences.shared.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    var followsField: Bool {
        guard case .listening = phase else { return false }
        return placement == .field
    }

    static var selectedPosition: PillPlacement.Position {
        MurmurPreferences.shared.string(forKey: PillPlacement.Position.key).flatMap(PillPlacement.Position.init) ?? .bottom
    }

    func preview(_ position: PillPlacement.Position) {
        guard phase == .hidden || phase == .preview || phase == .recoverable || phase == .copied else { return }
        recoveryText = nil
        placement = position
        handsFree = false
        field = nil
        phase = .preview
        show()
        hide(after: .seconds(2))
    }

    // MARK: Events from the dictation controller

    func listening() {
        recoveryText = nil
        if phase == .recoverable || phase == .copied || phase == .preview { finished() }
        guard isEnabled else { return }
        hideTask?.cancel()
        field = nil
        awaitingField?.cancel()
        placement = Self.selectedPosition
        phase = .listening(live: false)
        guard followsField else { return show() }
        awaitingField = Task {
            try? await Task.sleep(for: Self.fieldLimit)
            guard !Task.isCancelled else { return }
            show()
        }
    }

    /// The text box with focus, read again while you dictate because it moves and grows with the
    /// words. Nil, no box or a slow app, leaves the pill where it is.
    func follow(_ field: CGRect?) {
        guard followsField else { return }
        if let field { self.field = field }
        if awaitingField != nil { show() } else if let panel, panel.isVisible { position(panel) }
    }

    func setHandsFree(_ active: Bool) {
        handsFree = active
        if let panel, panel.isVisible { position(panel) }
    }

    func micLive() {
        if case .listening = phase { phase = .listening(live: true) }
    }

    func transcribing() {
        guard phase != .hidden else { return }
        phase = .transcribing
        if awaitingField != nil { show() }
        panel?.ignoresMouseEvents = true
    }

    func finished() {
        recoveryText = nil
        hide(after: .zero)
    }

    func cancelled() {
        guard phase != .hidden else { return }
        phase = .cancelled
        hide(after: .milliseconds(350))
    }

    func failed(available text: String? = nil) {
        guard isEnabled else { return }
        if phase == .hidden {
            placement = Self.selectedPosition
            field = nil
        }
        handsFree = false
        recoveryText = text?.isEmpty == false ? text : nil
        phase = recoveryText == nil ? .failed : .recoverable
        show()
        hide(after: phase == .recoverable ? .seconds(8) : .milliseconds(700))
    }

    func copyRecoveredText(to pasteboard: NSPasteboard = .general) {
        guard phase == .recoverable, let text = recoveryText else { return }
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return }
        recoveryText = nil
        phase = .copied
        show()
        hide(after: .milliseconds(850))
    }

    // MARK: Window

    /// How long the pill waits for the text box before it appears at the bottom center.
    private static let fieldLimit: Duration = .milliseconds(150)

    private func show() {
        hideTask?.cancel()
        awaitingField?.cancel()
        awaitingField = nil
        // A fresh window each time the pill appears. macOS doesn't reliably add a
        // hidden all-Spaces window to full-screen Spaces created after it was first
        // shown, so a reused panel can end up missing from the Space you're on.
        if let old = panel, !old.isVisible {
            old.contentView = nil
            panel = nil
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    private func hide(after delay: Duration) {
        hideTask?.cancel()
        awaitingField?.cancel()
        awaitingField = nil
        if phase != .recoverable || delay == .zero { panel?.ignoresMouseEvents = true }
        hideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            panel?.ignoresMouseEvents = true
            recoveryText = nil
            phase = .hidden
            // Let the collapse animation finish before removing the window.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
            panel?.contentView = nil
            panel = nil
        }
    }

    /// Room for the capsule, its shadow and its shake; the panel is transparent and ignores
    /// the mouse, so the empty part is invisible.
    private static let margin: CGFloat = 14
    var capsuleSize: CGSize {
        CGSize(width: phase == .recoverable ? 212 : handsFree ? 178 : 106, height: 40)
    }
    private var panelSize: CGSize {
        CGSize(width: capsuleSize.width + 2 * Self.margin, height: capsuleSize.height + 2 * Self.margin)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: panelSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // drawn by SwiftUI so it follows the capsule
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = PillHostingView(rootView: PillView(pill: self))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        return panel
    }

    private func position(_ panel: NSPanel) {
        let onField = field.flatMap { field in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: field.midX, y: field.midY)) }
        }
        guard let screen = onField ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let capsule = PillPlacement.origin(capsule: capsuleSize, field: field, screen: screen.visibleFrame, position: placement)
        let origin = CGPoint(x: capsule.x - Self.margin, y: capsule.y - Self.margin)
        if case .listening = phase { panel.ignoresMouseEvents = !handsFree }
        else { panel.ignoresMouseEvents = phase != .recoverable }
        let frame = CGRect(origin: origin, size: panelSize)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

// MARK: - View

private final class PillHostingView: NSHostingView<PillView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PillView: View {
    let pill: FlowPill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var isVisible: Bool { pill.phase != .hidden }
    private var label: String {
        switch pill.phase {
        case .hidden: ""
        case .preview: "Waveform preview"
        case .listening(live: false): "Starting microphone"
        case .listening(live: true): pill.handsFree ? "Listening hands-free" : "Listening"
        case .transcribing: "Finishing dictation"
        case .cancelled: "Cancelled"
        case .failed: "Dictation failed"
        case .recoverable: "Text ready to copy"
        case .copied: "Copied"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if pill.phase == .recoverable {
                Text("Text ready").font(.callout.weight(.medium))
                Button { pill.copyRecoveredText() } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.callout.weight(.semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(.mint, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy finished dictation")
                control("Dismiss", symbol: "xmark", primary: false) { pill.finished() }
            } else {
                if pill.handsFree {
                    control("Cancel dictation", symbol: "xmark", primary: false) { pill.onCancel?() }
                }
                indicator
                    .frame(width: 82, height: 26)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                if pill.handsFree {
                    control("Finish dictation", symbol: "checkmark", primary: true) { pill.onFinish?() }
                }
            }
        }
        .frame(width: pill.capsuleSize.width, height: pill.capsuleSize.height)
        .background {
            Capsule(style: .circular)
                .fill(tint.opacity(solid ? 1 : 0.95))
                .overlay(Capsule(style: .circular).strokeBorder(.white.opacity(0.2), lineWidth: 0.65))
                .shadow(color: .black.opacity(0.26), radius: 7, y: 3)
        }
        .foregroundStyle(.white)
        .scaleEffect(isVisible || reduceMotion ? 1 : 0.8)
        .opacity(isVisible ? 1 : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.87), value: isVisible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var indicator: some View {
        switch pill.phase {
        case .failed: Label("Failed", systemImage: "exclamationmark.circle").font(.callout.weight(.medium))
        case .copied: Label("Copied", systemImage: "checkmark").font(.callout.weight(.medium))
        case .cancelled: Label("Cancelled", systemImage: "xmark").font(.caption.weight(.medium))
        default:
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.15 : 1 / 30, paused: !isVisible)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                let level = pill.phase == .preview ? Float(0.67 + 0.25 * sin(5 * time)) : pill.meter.level
                WaveformBars(phase: pill.phase, level: level, time: reduceMotion ? 0 : time)
            }
        }
    }

    private func control(_ title: String, symbol: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(primary ? Color.black : Color.white)
                .frame(width: 28, height: 28)
                .background(primary ? Color.mint : Color.white.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private var tint: Color {
        pill.phase == .failed ? Color(red: 0.52, green: 0.07, blue: 0.1) : Color(white: 0.055)
    }
}

struct WaveformBars: View {
    let phase: FlowPill.Phase
    let level: Float
    let time: TimeInterval

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<13, id: \.self) { index in
                Capsule()
                    .fill(.white)
                    .frame(width: 3, height: height(index))
                    .opacity(opacity(index))
            }
        }
        .accessibilityHidden(true)
    }

    private func height(_ index: Int) -> CGFloat {
        guard phase == .listening(live: true) || phase == .preview else { return 3 }
        let i = Double(index)
        let envelope = 1 - 0.105 * abs(i - 6)
        let movement = 0.68 + 0.32 * sin(time * (6 + i * 0.8) + i * 1.7)
        return 3 + 19 * Double(level) * envelope * movement
    }

    private func opacity(_ index: Int) -> Double {
        switch phase {
        case .listening(live: false): 0.42
        case .transcribing: 0.34 + 0.66 * max(0, sin(time * 7 - Double(index) * 0.5))
        default: 1
        }
    }
}
