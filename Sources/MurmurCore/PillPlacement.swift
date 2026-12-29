import CoreGraphics

/// Waveform placement in AppKit coordinates (y goes up).
public enum PillPlacement {
    public enum Position: String, CaseIterable, Sendable {
        case bottom, center, field
        public static let key = "pillPosition"
    }
    /// From the top of the text to the capsule. Message boxes draw their border about 12 pt
    /// outside the text they report, so this leaves about 8 pt of air above the border.
    static let gap: CGFloat = 20
    /// From the bottom of the screen, or the Dock, to the capsule.
    static let bottomInset: CGFloat = 20

    /// The capsule's origin. `screen` is the visible part of the screen, without the menu bar and Dock.
    public static func origin(capsule: CGSize, field: CGRect?, screen: CGRect, position: Position = .bottom) -> CGPoint {
        let bottom = CGPoint(x: screen.midX - capsule.width / 2, y: screen.minY + bottomInset)
        switch position {
        case .bottom: return bottom
        case .center: return CGPoint(x: bottom.x, y: screen.midY - capsule.height / 2)
        case .field: break
        }
        // A page-sized editor has no "above": the capsule would be far from the words or off the screen.
        guard let field, field.width > 0, field.height > 0, field.height < screen.height / 2,
              screen.contains(CGPoint(x: field.midX, y: field.midY)),
              field.maxY + gap + capsule.height <= screen.maxY else { return bottom }
        let x = min(max(field.midX - capsule.width / 2, screen.minX), screen.maxX - capsule.width)
        return CGPoint(x: x, y: field.maxY + gap)
    }

    /// Accessibility frames have y going down from the top of the primary screen.
    public static func appKitRect(fromAccessibility rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
