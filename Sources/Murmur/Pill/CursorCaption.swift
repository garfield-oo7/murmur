import AppKit
import MurmurCore
import SwiftUI

/// Where the words show while you dictate.
enum LiveTextPlacement: String, CaseIterable, Identifiable {
    case off, pill, cursor, box
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .pill: "Above the waveform"
        case .cursor: "Near the text cursor"
        case .box: "In the text box"
        }
    }

    static let key = "liveTextPlacement"
    static var current: LiveTextPlacement {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .box
    }

    /// Live text used to be an on/off toggle. Whoever turned it off keeps it off.
    static func migrate() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: key) == nil, defaults.object(forKey: "showLiveText") as? Bool == false else { return }
        defaults.set(Self.off.rawValue, forKey: key)
    }
}

/// The live text in a small panel next to the text cursor (or the text field) you're
/// dictating into, or drawn inside the field itself, over it. It never takes focus or
/// clicks, and never touches the field: the text is pasted once, at release.
@Observable
final class CursorCaption {
    private(set) var caption: (settled: String, pending: String)?
    /// Whether the panel sits below the text, so the caption hugs its top edge.
    private(set) var below = true

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var host: NSView?
    @ObservationIgnored private var boxView: BoxTextView?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Hides the box once the read that placed it is too old.
    @ObservationIgnored private var expiry: Task<Void, Never>?
    /// What the box shows: its words, the read they were laid out from and that layout's ceiling.
    @ObservationIgnored private var drawn: (text: String, box: BoxAnchor, ceiling: CGFloat)?
    /// Gets where the box's words (and its backdrop) are while it shows them, and nil once it doesn't.
    @ObservationIgnored var onBoxFrame: ((CGRect?) -> Void)?

    /// Three lines of caption plus room for its shadow.
    private static let height: CGFloat = 84
    /// How long a box's geometry is trusted after its read started: reads are 0.5 s apart,
    /// plus up to ~0.75 s of Accessibility timeouts.
    static let boxLifetime: Duration = .seconds(1.5)

    /// Whether the words are drawn inside the text field now.
    var showsBox: Bool { boxView?.window?.isVisible == true && panel?.contentView === boxView }

    /// `frozen` (after key-up): a box keeps the words it drew, so the final text appears only
    /// in the field; a box not up stays hidden.
    func show(settled: String, pending: String, at anchor: TextAnchor, frozen: Bool = false) {
        let caret: CGRect?
        let field: CGRect
        switch anchor {
        case .box(let box):
            return frozen ? keepBox(box) : showBox(InBoxLayout.caption(settled: settled, pending: pending), in: box)
        case .caret(let rect, let frame):
            caret = rect
            field = frame
        case .field(let frame):
            caret = nil
            field = frame
        case .secure, .noField, .unknown:
            return hide()
        }
        guard !settled.isEmpty || !pending.isEmpty,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret ?? field) }) ?? NSScreen.screens.first
        else { return hide() }
        hideTask?.cancel()
        expiry?.cancel()
        let layout = CaretPanelLayout.frame(caret: caret, field: field, height: Self.height, screen: screen.visibleFrame)
        caption = (settled, pending)
        below = layout.below
        let panel = preparedPanel(frame: layout.frame)
        if let host, panel.contentView !== host { panel.contentView = host }
        panel.orderFrontRegardless()
        onBoxFrame?(nil)
    }

    /// Draws `text` inside the field from its caret, gray and italic like the Claude app.
    private func showBox(_ text: String, in box: BoxAnchor) {
        guard !text.isEmpty else { return hide() }
        hideTask?.cancel()
        caption = nil
        // An empty field grows no higher than the top of its screen.
        let ceiling = NSScreen.screens.first { $0.frame.intersects(box.textArea) }?.visibleFrame.maxY ?? box.textArea.maxY
        var sameRead = box
        if let drawn { sameRead.readAt = drawn.box.readAt }
        if showsBox, let drawn, drawn.text == text, drawn.box == sameRead, drawn.ceiling == ceiling {
            return expire(box.readAt)
        }
        let font = NSFont(descriptor: NSFont.systemFont(ofSize: box.fontSize).fontDescriptor.withSymbolicTraits(.italic),
                          size: box.fontSize) ?? .systemFont(ofSize: box.fontSize)
        let color = (box.textColor.flatMap(NSColor.init(cgColor:)) ?? .labelColor).withAlphaComponent(0.45)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let layout = InBoxLayout(caption: text, caret: box.caret, lineHeight: box.lineHeight, textArea: box.textArea,
                                 leadingSpace: box.leadingSpace, multiLine: box.multiLine,
                                 hasBackdrop: box.backdrop != nil, ceiling: ceiling) {
            NSAttributedString(string: $0, attributes: attributes).size().width
        }
        guard !layout.lines.isEmpty else { return hide() }
        let panel = preparedPanel(frame: layout.frame)
        let view = boxView ?? BoxTextView()
        boxView = view
        view.lines = layout.lines
        view.attributes = attributes
        view.backdrop = box.backdrop.map { (layout.backdrop, layout.topCornerRadius, $0) }
        view.needsDisplay = true
        if panel.contentView !== view { panel.contentView = view }
        panel.orderFrontRegardless()
        drawn = (text, box, ceiling)
        var words = layout.lines.reduce(CGRect.null) { $0.union($1.rect) }
        if box.backdrop != nil { words = words.union(layout.backdrop) }
        onBoxFrame?(words.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY))
        expire(box.readAt)
    }

    /// After key-up: a box already up stays as it is, trusted from a newer read that finds the
    /// field where the box was drawn. Moved, the box goes.
    private func keepBox(_ box: BoxAnchor) {
        guard showsBox, let drawn = drawn?.box, drawn.backdrop == box.backdrop,
              drawn.caret.isClose(to: box.caret), drawn.textArea.isClose(to: box.textArea) else { return hide() }
        expire(box.readAt)
    }

    private func expire(_ readAt: ContinuousClock.Instant) {
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(until: readAt + Self.boxLifetime, clock: .continuous)
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    /// The panel at `frame`, a fresh window each time it appears, for the same reason as
    /// the pill's.
    private func preparedPanel(frame: CGRect) -> NSPanel {
        if let old = panel, !old.isVisible {
            old.contentView = nil
            panel = nil
        }
        let panel = self.panel ?? makePanel(frame: frame)
        self.panel = panel
        // Drawn once the caller has set the new content, never with the old.
        panel.setFrame(frame, display: false)
        return panel
    }

    /// The final text stays up a moment, as in the pill. A box goes at once: it never shows
    /// the final text.
    func finished() {
        guard caption != nil, !showsBox else { return hide() }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        expiry?.cancel()
        caption = nil
        drawn = nil
        panel?.orderOut(nil)
        onBoxFrame?(nil)
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // One below the pill, so the words never cover it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: CursorCaptionView(model: self))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        self.host = host
        boxView = nil
        return panel
    }
}

/// The live words inside the field: each line where `InBoxLayout` put it, never wrapped
/// again, over a backdrop that hides an empty field's placeholder.
private final class BoxTextView: NSView {
    var lines: [InBoxLayout.Line] = []
    var attributes: [NSAttributedString.Key: Any] = [:]
    var backdrop: (rect: CGRect, topCornerRadius: CGFloat, color: CGColor)?

    override func draw(_ dirtyRect: NSRect) {
        if let backdrop {
            NSColor(cgColor: backdrop.color)?.setFill()
            let (rect, radius) = (backdrop.rect, backdrop.topCornerRadius)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            // Square bottom corners: the bottom is the field's own line.
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(radius, rect.height)).fill()
        }
        for line in lines {
            let string = NSAttributedString(string: line.text, attributes: attributes)
            string.draw(at: CGPoint(x: line.rect.minX, y: line.rect.midY - string.size().height / 2))
        }
    }
}

private struct CursorCaptionView: View {
    let model: CursorCaption

    /// The panel's padding (6 a side) plus the caption's own (14 a side).
    private static let horizontalPadding: CGFloat = 40
    /// About how wide a 13 pt character is, to fit three lines.
    private static let averageCharacterWidth: CGFloat = 7.4

    var body: some View {
        GeometryReader { proxy in
            if let caption = model.caption {
                let width = max(0, proxy.size.width - Self.horizontalPadding)
                CaptionView(settled: caption.settled, pending: caption.pending, lines: 3,
                            maxCharacters: 3 * Int(width / Self.averageCharacterWidth),
                            width: width, palette: .system)
                    .padding(6)
                    .frame(width: proxy.size.width, height: proxy.size.height,
                           alignment: model.below ? .topLeading : .bottomLeading)
            }
        }
        .accessibilityHidden(true)
    }
}
