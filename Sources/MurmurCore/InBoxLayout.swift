import CoreGraphics
import Foundation

/// The caret of a text field, in AppKit screen coordinates (y up), from one of the reads
/// that can find it.
public struct CaretLine: Equatable, Sendable {
    /// Zero wide at the insertion point; minY and height are the caret's glyph box.
    public var caret: CGRect
    /// The field's line pitch.
    public var lineHeight: CGFloat
    /// The font size this caret suggests, for a field that doesn't report one.
    public var estimatedFontSize: CGFloat

    /// The bounds of a collapsed range or of the selected text marker range. Up to 3 pt wide
    /// it is a caret (Cocoa and Gecko carets are 1-2 pt). Wider, it is the box of the whole
    /// line (Chromium at an empty line), which locates the caret only at a line start.
    public init?(caretBounds rect: CGRect, atLineStart: Bool) {
        guard rect.height > 0 else { return nil }
        if rect.width <= 3 {
            self.init(x: rect.minX, glyphBox: rect, lineHeight: rect.height * 1.4, estimatedFontSize: rect.height / 1.3)
        } else if atLineStart {
            self.init(x: rect.minX, glyphBox: rect, lineHeight: rect.height, estimatedFontSize: rect.height / 1.8)
        } else {
            return nil
        }
    }

    /// The bounds of the character before the caret: the caret is at its right edge.
    public init?(characterBefore rect: CGRect) {
        guard rect.height > 0 else { return nil }
        self.init(x: rect.maxX, glyphBox: rect, lineHeight: rect.height * 1.4, estimatedFontSize: rect.height / 1.3)
    }

    private init(x: CGFloat, glyphBox: CGRect, lineHeight: CGFloat, estimatedFontSize: CGFloat) {
        caret = CGRect(x: x, y: glyphBox.minY, width: 0, height: glyphBox.height)
        self.lineHeight = lineHeight
        self.estimatedFontSize = estimatedFontSize
    }

    /// The size to draw at. A reported size (this read's, else the last one read from the
    /// field) wins unless it is more than 40 % off the caret's estimate, as in a zoomed web
    /// view, where the caret is the truer measure. Without one, the estimate is kept to 11-20 pt.
    public func fontSize(reported: CGFloat?) -> CGFloat {
        if let reported, reported > 0 {
            return abs(reported - estimatedFontSize) <= reported * 0.4 ? reported : estimatedFontSize
        }
        return min(max(estimatedFontSize, 11), 20)
    }
}

extension CGRect {
    /// Every edge of `inner` is inside or on this rect's edges. Unlike `contains`, a
    /// zero-width caret on the edge counts.
    public func encloses(_ inner: CGRect) -> Bool {
        inner.minX >= minX && inner.maxX <= maxX && inner.minY >= minY && inner.maxY <= maxY
    }

    /// Every edge is within `tolerance` of the same edge of `other`.
    public func isClose(to other: CGRect, tolerance: CGFloat = 1) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(maxX - other.maxX) <= tolerance
            && abs(minY - other.minY) <= tolerance && abs(maxY - other.maxY) <= tolerance
    }
}

/// Where the live words go when drawn inside the text field itself: from the caret to the
/// end of its line, then on whole lines below it, in AppKit screen coordinates. An empty
/// multi-line field grows upward instead, as the field itself does.
public struct InBoxLayout: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var text: String
        /// Where to draw it, relative to `frame`'s bottom-left corner: the line's full height,
        /// with the text vertically centred.
        public var rect: CGRect
    }

    /// The window to draw in: the field's text area, taller when the words grow above it.
    public var frame: CGRect
    public var lines: [Line]
    /// What an empty field's backdrop covers, relative to `frame`: the caret's line, plus the
    /// lines grown above it and a little padding.
    public var backdrop: CGRect
    /// Rounds the backdrop's top corners once it has grown, so it reads as the field getting taller.
    public var topCornerRadius: CGFloat

    /// The most lines an empty field grows to.
    public static let maxGrownLines = 8

    /// Lays out `caption` from the caret on. When it doesn't fit, whole leading words are
    /// dropped behind a "…", and a single word too long for any line keeps only its end.
    /// Lines never scroll, so nothing can move up onto the caret line over the field's text.
    /// An empty (`hasBackdrop`) multi-line field instead grows: once its own lines are full,
    /// earlier lines stack above the caret's line, up to 8 lines and `ceiling`.
    /// `measure` gives a string's drawn width.
    public init(caption: String, caret: CGRect, lineHeight: CGFloat, textArea: CGRect, leadingSpace: Bool,
                multiLine: Bool, hasBackdrop: Bool, ceiling: CGFloat, measure measureUncached: (String) -> CGFloat) {
        // Wrapping measures the same strings again; measure each once.
        var widthOf: [String: CGFloat] = [:]
        func measure(_ string: String) -> CGFloat {
            if let width = widthOf[string] { return width }
            let width = measureUncached(string)
            widthOf[string] = width
            return width
        }
        let words = caption.split(whereSeparator: \.isWhitespace).map(String.init)
        // Same rule as the paste: no space before punctuation.
        let spaced = leadingSpace && words.first?.unicodeScalars.first
            .map { !CharacterSet.punctuationCharacters.contains($0) } == true
        let indent = caret.minX - textArea.minX + (spaced ? measure(" ") : 0)
        let count = Self.lineCount(caret: caret, lineHeight: lineHeight, textArea: textArea, multiLine: multiLine)
        let lineBottom = caret.midY - lineHeight / 2
        let padding = lineHeight / 4
        let above = multiLine && hasBackdrop && lineHeight > 0
            ? Int(max(0, min(CGFloat(Self.maxGrownLines - count),
                             ((ceiling - padding - lineBottom - lineHeight) / lineHeight).rounded(.down))))
            : 0
        let widths = [textArea.width - indent] + Array(repeating: textArea.width, count: count + above - 1)
        let wrapped = Self.fit(words, widths: widths, measure: measure)
        // Lines past the field's own move everything up, so the last line stays on the caret's.
        let shift = max(0, wrapped.count - count)
        lines = wrapped.enumerated().compactMap { index, text in
            guard !text.isEmpty else { return nil }
            let midY = caret.midY - CGFloat(index - shift) * lineHeight - textArea.minY
            return Line(text: text, rect: CGRect(x: index == 0 ? indent : 0, y: midY - lineHeight / 2,
                                                 width: widths[index], height: lineHeight))
        }
        let grownPadding = shift > 0 ? padding : 0
        backdrop = CGRect(x: 0, y: lineBottom - textArea.minY, width: textArea.width,
                          height: CGFloat(1 + shift) * lineHeight + grownPadding)
        topCornerRadius = grownPadding
        frame = textArea
        if shift > 0 { frame.size.height = max(textArea.height, backdrop.maxY) }
    }

    /// The settled and pending words as one caption, spaced as the pill's caption spaces them.
    public static func caption(settled: String, pending: String) -> String {
        let pending = pending.trimmingCharacters(in: .whitespaces)
        var settled = settled
        if !settled.isEmpty, !pending.isEmpty, settled.last?.isWhitespace == false { settled += " " }
        return settled + pending
    }

    /// The caret's line plus, in a multi-line field, the whole lines of `lineHeight` below it
    /// inside `textArea`. A quarter line of slack absorbs a pitch estimated from the caret's height.
    public static func lineCount(caret: CGRect, lineHeight: CGFloat, textArea: CGRect, multiLine: Bool) -> Int {
        guard multiLine, lineHeight > 0 else { return 1 }
        let below = (caret.midY - lineHeight / 2 - textArea.minY + lineHeight / 4) / lineHeight
        return 1 + max(0, Int(below.rounded(.down)))
    }

    /// Whether to draw in the field at all: not when the caret is on the field's last line
    /// with less than 4 em left on it.
    public static func hasRoom(caret: CGRect, lineHeight: CGFloat, textArea: CGRect, fontSize: CGFloat,
                               multiLine: Bool) -> Bool {
        textArea.maxX - caret.minX >= 4 * fontSize
            || lineCount(caret: caret, lineHeight: lineHeight, textArea: textArea, multiLine: multiLine) > 1
    }

    /// The whole caption if it wraps into `widths`, else the longest tail that does behind a
    /// "…", one string per line (empty for a line left blank because the next word didn't fit on it).
    private static func fit(_ words: [String], widths: [CGFloat], measure: (String) -> CGFloat) -> [String] {
        guard let last = words.last else { return [] }
        if let whole = wrap(words, widths: widths, measure: measure) { return whole }
        // Without the "…", a later start fits at least as easily: search for the first that fits.
        var (low, high) = (1, words.count)
        while low < high {
            let start = (low + high) / 2
            if wrap(Array(words[start...]), widths: widths, measure: measure) != nil { high = start } else { low = start + 1 }
        }
        // The "…" can push a word onto the next line, so from there take the first start that fits with it.
        for start in low..<words.count {
            if let lines = wrap(["…" + words[start]] + words[(start + 1)...], widths: widths, measure: measure) {
                return lines
            }
        }
        // The last word alone is too long (a URL, a path): keep as much of its end as fits.
        var kept: [String] = []
        for length in 1..<last.count {
            guard let lines = wrap(["…" + last.suffix(length)], widths: widths, measure: measure) else { break }
            kept = lines
        }
        return kept
    }

    private static func wrap(_ tokens: [String], widths: [CGFloat], measure: (String) -> CGFloat) -> [String]? {
        var lines: [String] = []
        var current = ""
        for token in tokens {
            while true {
                guard lines.count < widths.count else { return nil }
                let candidate = current.isEmpty ? token : current + " " + token
                if measure(candidate) <= widths[lines.count] {
                    current = candidate
                    break
                }
                lines.append(current)
                current = ""
            }
        }
        return lines + [current]
    }
}

extension InBoxLayout {
    /// Where the pill's capsule goes while words are drawn in a field: where it is unless it
    /// would cover them, else just below them, else just above them, kept on `screen` (its
    /// whole frame, so below the words may be over the Dock).
    public static func capsule(_ capsule: CGRect, clearOf words: CGRect, screen: CGRect, gap: CGFloat = 6) -> CGRect {
        guard capsule.intersects(words) else { return capsule }
        var moved = capsule
        moved.origin.y = words.minY - gap - capsule.height
        if screen.encloses(moved) { return moved }
        moved.origin.y = words.maxY + gap
        return screen.encloses(moved) ? moved : capsule
    }
}
