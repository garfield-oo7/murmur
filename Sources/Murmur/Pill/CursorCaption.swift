import AppKit
import MurmurCore
import SwiftUI

/// Where the words show while you dictate.
enum LiveTextPlacement: String, CaseIterable, Identifiable {
    case off, pill, cursor
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .pill: "Above the waveform"
        case .cursor: "Near the text cursor"
        }
    }

    static let key = "liveTextPlacement"
    static var current: LiveTextPlacement {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .cursor
    }

    /// Live text used to be an on/off toggle. Whoever turned it off keeps it off.
    static func migrate() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: key) == nil, defaults.object(forKey: "showLiveText") as? Bool == false else { return }
        defaults.set(Self.off.rawValue, forKey: key)
    }
}

/// The live text in a small panel next to the text cursor (or the text field) you're
/// dictating into. It never takes focus or clicks, and never touches the field: the text is
/// pasted once, at release.
@Observable
final class CursorCaption {
    private(set) var caption: (settled: String, pending: String)?
    /// Whether the panel sits below the text, so the caption hugs its top edge.
    private(set) var below = true

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// Three lines of caption plus room for its shadow.
    private static let height: CGFloat = 84

    func show(settled: String, pending: String, at anchor: TextAnchor) {
        let caret: CGRect?
        let field: CGRect
        switch anchor {
        case .caret(let rect, let frame):
            caret = rect
            field = frame
        case .field(let frame):
            caret = nil
            field = frame
        case .box, .secure, .noField, .unknown:
            return hide()
        }
        guard !settled.isEmpty || !pending.isEmpty,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret ?? field) }) ?? NSScreen.screens.first
        else { return hide() }
        hideTask?.cancel()
        let layout = CaretPanelLayout.frame(caret: caret, field: field, height: Self.height, screen: screen.visibleFrame)
        caption = (settled, pending)
        below = layout.below
        // A fresh window each time it appears, for the same reason as the pill's.
        if let old = panel, !old.isVisible {
            old.contentView = nil
            panel = nil
        }
        let panel = self.panel ?? makePanel(frame: layout.frame)
        self.panel = panel
        panel.setFrame(layout.frame, display: true)
        panel.orderFrontRegardless()
    }

    /// The final text stays up a moment, as in the pill.
    func finished() {
        guard caption != nil else { return hide() }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        caption = nil
        panel?.orderOut(nil)
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: CursorCaptionView(model: self))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        return panel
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
