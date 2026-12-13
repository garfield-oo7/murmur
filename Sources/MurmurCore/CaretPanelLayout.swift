import CoreGraphics

/// Where the live-text panel goes next to a text field, in AppKit screen coordinates
/// (origin at the bottom left of the primary screen, y up).
public enum CaretPanelLayout {
    /// Space between the text and the panel.
    public static let gap: CGFloat = 4

    /// An Accessibility rect (origin at the top left of the primary screen, y down) in
    /// AppKit coordinates.
    public static func appKitRect(fromAccessibility rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The panel is as wide as the field (320-640 pt) and starts at its left edge. With a
    /// caret it goes below the caret's line if it fits on `screen`, else above it; without
    /// one, above the field if it fits, else below it. `below` says which, so the content can
    /// sit on the edge next to the text.
    public static func frame(caret: CGRect?, field: CGRect, height: CGFloat,
                             screen: CGRect) -> (frame: CGRect, below: Bool) {
        let width = min(max(field.width, 320), 640, screen.width)
        let x = min(max(field.minX, screen.minX), screen.maxX - width)
        let below: Bool
        let y: CGFloat
        if let caret {
            below = caret.minY - gap - height >= screen.minY
            y = below ? caret.minY - gap - height : caret.maxY + gap
        } else {
            below = field.maxY + gap + height > screen.maxY
            y = below ? field.minY - gap - height : field.maxY + gap
        }
        let clampedY = min(max(y, screen.minY), screen.maxY - height)
        return (CGRect(x: x, y: clampedY, width: width, height: height), below)
    }
}
