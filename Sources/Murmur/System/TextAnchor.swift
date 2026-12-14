import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MurmurCore
import os
import Synchronization

/// Where the text being dictated into is on screen, in AppKit screen coordinates.
nonisolated enum TextAnchor: Equatable, Sendable {
    /// A text field whose caret is at the end of its text, with everything needed to draw the
    /// words inside it.
    case box(BoxAnchor)
    /// The selection or the character before the caret, inside its text field.
    case caret(CGRect, field: CGRect)
    /// A text field whose caret position can't be read.
    case field(CGRect)
    /// A password field, or secure input is on: show no words anywhere.
    case secure
    /// No text field found, or not looked for (`secureOnly`).
    case noField
    /// Not read yet, or the read couldn't tell which element has focus, whether it is a
    /// password field, or (for an element that isn't one) where it is.
    case unknown

    /// The case name without coordinates, for the log.
    var kind: String {
        switch self {
        case .box: "box"
        case .caret: "caret"
        case .field: "field"
        case .secure: "secure"
        case .noField: "noField"
        case .unknown: "unknown"
        }
    }

    /// The text field's frame, for a caret or a field.
    var fieldFrame: CGRect? {
        switch self {
        case .caret(_, let field), .field(let field): field
        default: nil
        }
    }

    /// Which reads `resolve` makes.
    enum Reads {
        /// Only whether the focused element is a password field.
        case secureOnly
        /// Also where its caret or the field is.
        case field
        /// Also whether the words can be drawn inside the field (`.box`).
        case box
    }

    /// One read: the anchor, and the focused element if the app named it.
    struct Read: @unchecked Sendable { // AXUIElement can be used from any thread.
        let anchor: TextAnchor
        let element: AXUIElement?
        /// The element's subrole read, if one was made.
        let subrole: WriteSafety.Subrole?
        /// `anchor`, or the caret or field a `.box` stands in for, for the caret panel.
        let panelAnchor: TextAnchor
        /// The box reads timed out, so `anchor` is the caret or field only for want of an answer.
        let boxTimedOut: Bool

        init(anchor: TextAnchor, element: AXUIElement?, subrole: WriteSafety.Subrole? = nil,
             panelAnchor: TextAnchor? = nil, boxTimedOut: Bool = false) {
            self.anchor = anchor
            self.element = element
            self.subrole = subrole
            self.panelAnchor = panelAnchor ?? anchor
            self.boxTimedOut = boxTimedOut
        }
    }

    /// Reads the focused element of the app with `pid` through the Accessibility API. Each
    /// call waits at most 0.25 s, so run it off the main actor.
    ///
    /// A read that fails without saying there is no focused element or no subrole ends in
    /// `.unknown` with no element, since it may be a password field. A timeout on the subrole,
    /// or on the position, size or role of an element that isn't a password field, ends in
    /// `.unknown` with the element, so a field already checked keeps its anchor. A failed
    /// caret read falls back to the field.
    ///
    /// Electron apps (T3 Code, Slack) build their accessibility tree only for assistive
    /// apps. Except with `.secureOnly` reads, an app that reports no focused element is asked to build it
    /// (once per process, unless the request timed out), and the next read finds the field.
    ///
    /// With `.box` reads, a caret or field that passes every check in `box(of:)` becomes
    /// `.box`; any other outcome, a timeout included, keeps the caret or field.
    static func resolve(pid: pid_t, primaryScreenHeight: CGFloat, reads: Reads) -> Read {
        let started = ContinuousClock.now
        if IsSecureEventInputEnabled() {
            note("secure input on (pid \(pid))")
            return Read(anchor: .secure, element: nil)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if reads == .box { enhanceFirefox(app, pid: pid) }
        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard focusedResult == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            if reads != .secureOnly, !accessibilityRequested.withLock({ $0.contains(pid) }),
               AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) != .cannotComplete {
                accessibilityRequested.withLock { _ = $0.insert(pid) }
            }
            let noFocus = [.success, .noValue, .attributeUnsupported].contains(focusedResult)
            note("no focused element in pid \(pid) (AX error \(focusedResult.rawValue))")
            return Read(anchor: noFocus ? .noField : .unknown, element: nil)
        }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: CFTypeRef?
        let subrole = WriteSafety.Subrole(AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value),
                                          subrole: value as? String)
        switch subrole {
        case .secure:
            // Whether password fields turn Secure Event Input on, which is checked first.
            note("pid \(pid): password field, secure input \(IsSecureEventInputEnabled() ? "on" : "off")")
            return Read(anchor: .secure, element: element, subrole: subrole)
        // A field with no subrole shows live text, but its read is no answer for the write.
        case .notSecure, .failed(.noValue), .failed(.attributeUnsupported): break
        case .failed(.cannotComplete): return Read(anchor: .unknown, element: element)
        case .failed: return Read(anchor: .unknown, element: nil)
        }
        if reads == .secureOnly { return Read(anchor: .noField, element: element, subrole: subrole) }
        let anchor = (try? geometry(of: element, primaryScreenHeight: primaryScreenHeight)) ?? .unknown
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let found = "pid \(pid): \(role as? String ?? "?") → \(anchor.kind)"
        guard reads == .box, let field = anchor.fieldFrame else {
            note(found)
            return Read(anchor: anchor, element: element, subrole: subrole)
        }
        var facts: [String] = []
        let box: BoxAnchor?
        var timedOut = false
        do {
            box = try self.box(of: element, role: role as? String, pid: pid, field: field,
                               primaryScreenHeight: primaryScreenHeight, readAt: started, facts: &facts)
        } catch {
            facts.insert("timed out", at: 0)
            box = nil
            timedOut = true
        }
        let ms = (ContinuousClock.now - started) / .milliseconds(1)
        note("\(found), box: \(facts.joined(separator: ", "))", detail: String(format: " (read %.0f ms)", ms))
        return Read(anchor: box.map(TextAnchor.box) ?? anchor, element: element, subrole: subrole,
                    panelAnchor: anchor, boxTimedOut: timedOut)
    }

    private static func geometry(of element: AXUIElement, primaryScreenHeight: CGFloat) throws -> TextAnchor {
        guard let origin = value(try attribute(kAXPositionAttribute, of: element), .cgPoint, CGPoint.zero),
              let size = value(try attribute(kAXSizeAttribute, of: element), .cgSize, CGSize.zero),
              size.width > 0, size.height > 0 else { return .noField }
        let field = CGRect(origin: origin, size: size)
        func appKit(_ rect: CGRect) -> CGRect {
            CaretPanelLayout.appKitRect(fromAccessibility: rect, primaryScreenHeight: primaryScreenHeight)
        }

        if var range = value(try? attribute(kAXSelectedTextRangeAttribute, of: element), .cfRange, CFRange()) {
            // At an empty caret, the character before it: Chromium returns no height for an
            // empty range.
            if range.length == 0, range.location > 0 { range = CFRange(location: range.location - 1, length: 1) }
            var bounds: CFTypeRef?
            if let rangeValue = AXValueCreate(.cfRange, &range),
               AXUIElementCopyParameterizedAttributeValue(
                   element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &bounds) == .success,
               let caret = value(bounds, .cgRect, CGRect.zero), caret.height > 0,
               field.insetBy(dx: -2, dy: -2).contains(caret) {
                return .caret(appKit(caret), field: appKit(field))
            }
        }
        return try isTextInput(element) ? .field(appKit(field)) : .noField
    }

    /// Whether the words can be drawn inside `field` (AppKit coordinates), and where. Nil
    /// for a field that fails a check; throws `NoAnswer` when a read times out. `facts` gets
    /// what the reads found, for the log: counts, geometry and colours, never the text.
    private static func box(of element: AXUIElement, role: String?, pid: pid_t, field: CGRect,
                            primaryScreenHeight: CGFloat, readAt: ContinuousClock.Instant,
                            facts: inout [String]) throws -> BoxAnchor? {
        func appKit(_ rect: CGRect) -> CGRect {
            CaretPanelLayout.appKitRect(fromAccessibility: rect, primaryScreenHeight: primaryScreenHeight)
        }
        func rejected(_ reason: String) -> BoxAnchor? {
            facts.insert("no (\(reason))", at: 0)
            return nil
        }
        guard try isTextInput(element) else { return rejected("not a text input") }

        // The text, to tell where the caret is in it. Never logged.
        guard let count = (try attribute(kAXNumberOfCharactersAttribute, of: element) as? NSNumber)?.intValue
        else { return rejected("no character count") }
        facts.append("\(count) chars")
        guard count <= 20_000 else { return rejected("too long") }
        guard let selection = value(try attribute(kAXSelectedTextRangeAttribute, of: element), .cfRange, CFRange())
        else { return rejected("no selection") }
        guard let text = try attribute(kAXValueAttribute, of: element) as? String else { return rejected("no value") }
        let blank = TextTail.isBlank(value: text)
        facts.append(blank ? "blank" : "not blank")
        guard TextTail.isAtEnd(value: text, selection: selection) else { return rejected("caret not at the end") }
        let location = selection.location
        let atLineStart = TextTail.isAtLineStart(value: text, location: location)

        // The caret: the first read that finds one inside the field. Each read tried is
        // logged, to see why an app has no caret.
        func bounds(_ read: String, _ name: String, _ argument: CFTypeRef) throws -> CGRect? {
            guard let rect = value(try parameterized(name, of: element, argument), .cgRect, CGRect.zero).map(appKit)
            else {
                facts.append("\(read) none")
                return nil
            }
            let inside = field.insetBy(dx: -2, dy: -2).encloses(rect)
            facts.append("\(read) \(inside ? "" : "outside ")\(describe(rect))")
            return inside ? rect : nil
        }
        func range(_ location: Int, _ length: Int) -> CFTypeRef? {
            var range = CFRange(location: location, length: length)
            return AXValueCreate(.cfRange, &range)
        }
        var line: CaretLine?
        var via = ""
        if let arg = range(location, 0), let rect = try bounds("a", kAXBoundsForRangeParameterizedAttribute, arg) {
            (line, via) = (CaretLine(caretBounds: rect, atLineStart: atLineStart), "a")
        }
        if line == nil {
            if let marker = try attribute("AXSelectedTextMarkerRange", of: element) {
                if let rect = try bounds("b", "AXBoundsForTextMarkerRange", marker) {
                    (line, via) = (CaretLine(caretBounds: rect, atLineStart: atLineStart), "b")
                }
            } else {
                facts.append("b no marker")
            }
        }
        if line == nil, !atLineStart, let arg = range(location - 1, 1),
           let rect = try bounds("c", kAXBoundsForRangeParameterizedAttribute, arg) {
            (line, via) = (CaretLine(characterBefore: rect), "c")
        }
        guard var line else { return rejected("no caret\(atLineStart ? " at a line start" : "")") }
        facts.append("caret via \(via) \(describe(line.caret)), line \(format(line.lineHeight))")

        // The text area: the field's only child (the box inside its padding), else the field
        // inset a little, cut to the window so nothing is drawn where the field is scrolled off.
        var textArea = field.insetBy(dx: 4, dy: 2)
        var children: CFIndex = 0
        switch AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &children) {
        case .cannotComplete: throw NoAnswer()
        case .success where children == 1:
            var array: CFArray?
            switch AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 1, &array) {
            case .cannotComplete: throw NoAnswer()
            case .success:
                if let child = (array as? [AXUIElement])?.first, let frame = try frame(of: child),
                   field.encloses(appKit(frame)) {
                    textArea = appKit(frame)
                }
            default: break
            }
        default: break
        }
        if let window = try attribute(kAXWindowAttribute, of: element), CFGetTypeID(window) == AXUIElementGetTypeID(),
           let frame = try frame(of: window as! AXUIElement) {
            textArea = textArea.intersection(appKit(frame))
        }
        facts.append("area \(describe(textArea))")
        // Text areas and editable web pages (whole-page editors) wrap; text fields, combo boxes
        // and search fields keep one line.
        let multiLine = role == kAXTextAreaRole || role == "AXWebArea"
        facts.append(multiLine ? "multi-line" : "single-line")
        // A blank field may report its whole box for the caret (T3 Code at times): typing starts
        // on the first line of its text area.
        if blank, !textArea.isNull, !textArea.encloses(line.caret),
           let first = CaretLine(caretBounds: CGRect(x: textArea.minX, y: textArea.maxY - min(textArea.height, line.lineHeight),
                                                     width: textArea.width, height: min(textArea.height, line.lineHeight)),
                                 atLineStart: true) {
            line = first
            facts.append("caret on the first line \(describe(line.caret)), line \(format(line.lineHeight))")
        }
        guard !textArea.isNull, textArea.encloses(line.caret) else { return rejected("caret outside the text area") }

        // Font size and colour: of the character before the caret, or of the lone line break
        // an empty composer may hold. A field read without them uses the last ones read.
        var reportedSize: CGFloat?
        var reportedColor: CGColor?
        let styled = location > 0 && !blank ? location - 1 : count >= 1 && blank ? 0 : nil
        if let styled, let arg = range(styled, 1),
           let string = try parameterized(kAXAttributedStringForRangeParameterizedAttribute, of: element, arg)
               as? NSAttributedString, string.length > 0 {
            let attributes = string.attributes(at: 0, effectiveRange: nil)
            if let font = attributes[NSAttributedString.Key("AXFont")] as? [String: Any] {
                reportedSize = (font["AXFontSize"] as? NSNumber).map { CGFloat($0.doubleValue) }
            }
            if let color = attributes[NSAttributedString.Key("AXForegroundColor")] {
                if CFGetTypeID(color as CFTypeRef) == CGColor.typeID {
                    reportedColor = (color as! CGColor)
                } else {
                    reportedColor = (color as? NSColor)?.cgColor
                }
            }
        }
        let cached = styles.withLock { $0.remember(Unchecked(value: element), pid: pid, size: reportedSize, color: reportedColor) }
        let fontSize = line.fontSize(reported: cached.size)
        let textColor = cached.color
        let source = reportedSize.map { "read \(format($0))" } ?? cached.size.map { "cached \(format($0))" } ?? "none read"
        facts.append("font \(format(fontSize)) (\(source))")
        facts.append("colour \(textColor.map(describe) ?? "none")\(reportedColor == nil && textColor != nil ? " (cached)" : "")")

        // An empty field shows its placeholder under the words unless a backdrop covers it,
        // and AX has no background colour: only apps whose colours were measured get one.
        var backdrop: CGColor?
        if blank {
            let placeholder = (try attribute("AXPlaceholderValue", of: element) as? String)?.utf16.count ?? 0
            facts.append("placeholder \(placeholder)")
            if placeholder > 0 {
                let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
                backdrop = textColor.flatMap { color in
                    backdrops[bundle]?.first { matches($0.text, color) }?.backdrop
                }
                guard backdrop != nil else { return rejected("placeholder, no backdrop colour for \(bundle)") }
                facts.append("backdrop \(describe(backdrop!))")
            }
        }

        guard InBoxLayout.hasRoom(caret: line.caret, lineHeight: line.lineHeight, textArea: textArea,
                                  fontSize: fontSize, multiLine: multiLine) else { return rejected("no room after the caret") }
        facts.insert("yes", at: 0)
        return BoxAnchor(caret: line.caret, lineHeight: line.lineHeight, textArea: textArea, fontSize: fontSize,
                         textColor: textColor, leadingSpace: TextTail.needsLeadingSpace(value: text, location: location),
                         backdrop: backdrop, multiLine: multiLine, readAt: readAt)
    }

    /// The colour behind an empty field's placeholder, by bundle ID and the field's text
    /// colour (one entry per theme), measured from screenshots.
    private static let backdrops: [String: [(text: [CGFloat], backdrop: CGColor)]] = [
        // T3 Code's dark composer.
        "com.t3tools.t3code": [([0.961, 0.961, 0.961], CGColor(srgbRed: 14 / 255, green: 14 / 255, blue: 14 / 255, alpha: 1))],
    ]

    /// Whether a text colour read is the measured one, give or take rounding.
    private static func matches(_ measured: [CGFloat], _ color: CGColor) -> Bool {
        guard let components = color.components, components.count >= measured.count else { return false }
        return zip(measured, components).allSatisfy { abs($0 - $1) <= 0.02 }
    }

    /// Firefox reports only its window as focused until an assistive app asks for its full
    /// tree, once per process, and only when live text is drawn in the field.
    private static func enhanceFirefox(_ app: AXUIElement, pid: pid_t) {
        guard !enhanceChecked.withLock({ $0.contains(pid) }) else { return }
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "org.mozilla.firefox" else {
            enhanceChecked.withLock { _ = $0.insert(pid) }
            return
        }
        // Known side effect: some apps animate window moves differently while this is on.
        let result = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        log.notice("anchor: asked Firefox (pid \(pid)) for its accessibility tree: AX error \(result.rawValue)")
        if result != .cannotComplete { enhanceChecked.withLock { _ = $0.insert(pid) } }
    }

    /// Processes already checked for `enhanceFirefox`.
    private static let enhanceChecked = Mutex<Set<pid_t>>([])

    /// The last font size and text colour read per element, and text colour per app, for a
    /// read that gets none (an empty field may carry no style).
    private struct StyleCache {
        // AXUIElement can be used from any thread.
        var elements: [(element: Unchecked<AXUIElement>, size: CGFloat?, color: CGColor?)] = []
        var colors: [pid_t: CGColor] = [:]

        /// Stores what this read found and returns what is known for the element: this
        /// read's values, else the last ones (the colour falls back to the app's).
        mutating func remember(_ element: Unchecked<AXUIElement>, pid: pid_t, size: CGFloat?,
                               color: CGColor?) -> (size: CGFloat?, color: CGColor?) {
            let index = elements.firstIndex { CFEqual($0.element.value, element.value) }
            let old = index.map { elements.remove(at: $0) }
            let entry = (element: element, size: size ?? old?.size, color: color ?? old?.color)
            elements.append(entry)
            if elements.count > 8 { elements.removeFirst() }
            if let color { colors[pid] = color }
            if colors.count > 8, let other = colors.keys.first(where: { $0 != pid }) { colors[other] = nil }
            return (entry.size, entry.color ?? colors[pid])
        }
    }

    private static let styles = Mutex(StyleCache())

    private static let accessibilityRequested = Mutex<Set<pid_t>>([])

    /// Logs what the reads find when it changes, to see why live text lands where it does.
    /// `detail` is logged but not compared, so a timing alone doesn't log a line.
    private static func note(_ message: String, detail: String = "") {
        let changed = lastNote.withLock { last in
            defer { last = message }
            return last != message
        }
        if changed { log.notice("anchor: \(message + detail, privacy: .public)") }
    }

    private static func format(_ value: CGFloat) -> String { String(format: "%.1f", value) }

    private static func describe(_ rect: CGRect) -> String {
        "\(format(rect.minX)),\(format(rect.minY)) \(format(rect.width))x\(format(rect.height))"
    }

    private static func describe(_ color: CGColor) -> String {
        let components = (color.components ?? []).map { String(format: "%.3f", $0) }.joined(separator: " ")
        return "(\(components)) \(color.colorSpace?.name as String? ?? "?")"
    }

    private static let lastNote = Mutex("")
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "anchor")

    private static func isTextInput(_ element: AXUIElement) throws -> Bool {
        guard let role = try attribute(kAXRoleAttribute, of: element) as? String else { return false }
        if [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) { return true }
        // An editable web page (contenteditable body or designMode).
        var settable: DarwinBoolean = false
        return role == "AXWebArea"
            && AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private struct NoAnswer: Error {}

    /// The attribute's value, or nil if the read failed. Throws `NoAnswer` if the app didn't
    /// answer in time.
    private static func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .cannotComplete: throw NoAnswer()
        default: return nil
        }
    }

    /// A parameterized attribute's value, or nil if the read failed. Throws `NoAnswer` if
    /// the app didn't answer in time.
    private static func parameterized(_ name: String, of element: AXUIElement, _ argument: CFTypeRef) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &value) {
        case .success: return value
        case .cannotComplete: throw NoAnswer()
        default: return nil
        }
    }

    /// An element's frame in Accessibility coordinates, read with the same 0.25 s limit.
    private static func frame(of element: AXUIElement) throws -> CGRect? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let origin = value(try attribute(kAXPositionAttribute, of: element), .cgPoint, CGPoint.zero),
              let size = value(try attribute(kAXSizeAttribute, of: element), .cgSize, CGSize.zero),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func value<T: BitwiseCopyable>(_ ref: CFTypeRef?, _ type: AXValueType, _ initial: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = initial
        return AXValueGetValue(ref as! AXValue, type, &result) ? result : nil
    }
}

/// Where and how to draw the live words inside a text field, in AppKit screen coordinates.
nonisolated struct BoxAnchor: Equatable, Sendable {
    /// Zero wide at the insertion point; minY and height are the caret's glyph box.
    var caret: CGRect
    /// The field's line pitch.
    var lineHeight: CGFloat
    /// Where text can be drawn: the field inside its padding, cut to its window.
    var textArea: CGRect
    var fontSize: CGFloat
    /// The field's text colour; nil draws in the label colour.
    var textColor: CGColor?
    /// The paste will put a space before the words.
    var leadingSpace: Bool
    /// The colour to cover an empty field's placeholder with, in an app whose colours are known.
    var backdrop: CGColor?
    /// The field wraps onto more lines (a text area), so an empty one grows as the words come.
    var multiLine: Bool
    /// When the read that found this started; the box hides once that is too long ago.
    var readAt: ContinuousClock.Instant
}
