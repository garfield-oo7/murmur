import AppKit
import MurmurCore
import SwiftUI

/// The recording indicator: a small dark capsule just above the text box you dictate into
/// (bottom center of the screen without one) whose white bars follow the microphone level.
@Observable
final class FlowPill {
    enum Phase: Equatable {
        case hidden
        case listening(live: Bool)
        case transcribing
        case cancelled
        case failed
    }

    static let enabledKey = "showPill"

    private(set) var phase = Phase.hidden
    /// When the current shake (cancel / error) started, for the view's animation.
    private(set) var shakeStart = Date.distantPast
    let meter: LevelMeter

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

    // MARK: Events from the dictation controller

    func listening() {
        guard isEnabled else { return }
        phase = .listening(live: false)
        guard panel?.isVisible != true else { return show() }
        hideTask?.cancel()
        field = nil
        awaitingField?.cancel()
        awaitingField = Task {
            try? await Task.sleep(for: Self.fieldLimit)
            guard !Task.isCancelled else { return }
            show()
        }
    }

    /// The text box with focus, read again while you dictate because it moves and grows with the
    /// words. Nil, no box or a slow app, leaves the pill where it is.
    func follow(_ field: CGRect?) {
        guard case .listening = phase else { return }
        if let field { self.field = field }
        if awaitingField != nil { show() } else if let panel, panel.isVisible { position(panel) }
    }

    func micLive() {
        if case .listening = phase { phase = .listening(live: true) }
    }

    func transcribing() {
        guard phase != .hidden else { return }
        phase = .transcribing
    }

    func finished() {
        hide(after: .zero)
    }

    func cancelled() {
        guard phase != .hidden else { return }
        shakeStart = .now
        phase = .cancelled
        hide(after: .milliseconds(350))
    }

    func failed() {
        guard isEnabled else { return }
        show()
        shakeStart = .now
        phase = .failed
        hide(after: .milliseconds(700))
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
        hideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            phase = .hidden
            // Let the collapse animation finish before removing the window.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
        }
    }

    /// Room for the capsule, its shadow and its shake; the panel is transparent and ignores
    /// the mouse, so the empty part is invisible.
    private static let margin: CGFloat = 14
    private static let panelSize = CGSize(width: PillView.capsuleSize.width + 2 * margin,
                                          height: PillView.capsuleSize.height + 2 * margin)

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.panelSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // drawn by SwiftUI so it follows the capsule
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: PillView(pill: self))
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        return panel
    }

    private func position(_ panel: NSPanel) {
        let onField = field.flatMap { field in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: field.midX, y: field.midY)) }
        }
        guard let screen = onField ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let capsule = PillPlacement.origin(capsule: PillView.capsuleSize, field: field, screen: screen.visibleFrame)
        let origin = CGPoint(x: capsule.x - Self.margin, y: capsule.y - Self.margin)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }
}

// MARK: - View

private struct PillView: View {
    let pill: FlowPill

    private static let barCount = 11
    private static let barWidth: CGFloat = 3
    private static let barSpacing: CGFloat = 3
    private static let minBar: CGFloat = 3
    private static let maxBar: CGFloat = 18
    private static let horizontalPadding: CGFloat = 16
    private static let verticalPadding: CGFloat = 9
    static let capsuleSize = CGSize(
        width: CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing + 2 * horizontalPadding,
        height: maxBar + 2 * verticalPadding)

    private var isVisible: Bool { pill.phase != .hidden }

    var body: some View {
        bars
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    private var bars: some View {
        // 30 fps is plenty for the bars, and halves (or quarters, at 120 Hz) the redraws.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isVisible)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let level = CGFloat(pill.meter.level)
            HStack(spacing: Self.barSpacing) {
                ForEach(0..<Self.barCount, id: \.self) { i in
                    Capsule()
                        .fill(.white)
                        .frame(width: Self.barWidth, height: barHeight(i, t: t, level: level))
                        .opacity(barOpacity(i, t: t))
                }
            }
            .frame(height: Self.maxBar)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .background(capsuleBackground)
            .offset(x: shakeOffset(at: context.date))
        }
        .scaleEffect(isVisible ? 1 : 0.4, anchor: .bottom)
        .opacity(isVisible ? 1 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isVisible)
        .animation(.easeOut(duration: 0.15), value: pill.phase)
    }

    private var capsuleBackground: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(tint.opacity(0.72)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private var tint: Color {
        pill.phase == .failed ? Color(red: 0.55, green: 0.08, blue: 0.08) : .black
    }

    /// Center-weighted envelope × the mic level, with a per-bar wobble so it looks alive.
    private func barHeight(_ i: Int, t: TimeInterval, level: CGFloat) -> CGFloat {
        switch pill.phase {
        case .listening(live: true):
            let center = CGFloat(Self.barCount - 1) / 2
            let envelope = 0.35 + 0.65 * (1 - abs(CGFloat(i) - center) / (center + 1))
            let wobble = 0.6 + 0.4 * sin(t * (7 + Double(i) * 1.3) + Double(i) * 1.7)
            let idle = 0.08 * (0.5 + 0.5 * sin(t * 2.4 + Double(i) * 0.8)) // a faint breath in silence
            let amount = max(level * envelope * wobble, idle)
            return Self.minBar + (Self.maxBar - Self.minBar) * amount
        default:
            return Self.minBar
        }
    }

    private func barOpacity(_ i: Int, t: TimeInterval) -> Double {
        switch pill.phase {
        case .listening(live: false):
            return 0.5 // waiting for the mic
        case .transcribing:
            // A highlight sweeping left to right while the text is produced.
            return 0.35 + 0.65 * max(0, sin(t * 7 - Double(i) * 0.55))
        default:
            return 1
        }
    }

    private func shakeOffset(at date: Date) -> CGFloat {
        guard pill.phase == .cancelled || pill.phase == .failed else { return 0 }
        let elapsed = date.timeIntervalSince(pill.shakeStart)
        guard elapsed < 0.35 else { return 0 }
        return sin(elapsed * 55) * 6 * (1 - elapsed / 0.35)
    }
}
