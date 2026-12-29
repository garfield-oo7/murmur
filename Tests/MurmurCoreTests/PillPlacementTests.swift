import CoreGraphics
import Testing
@testable import MurmurCore

struct PillPlacementTests {
    let capsule = CGSize(width: 95, height: 36)
    let screen = CGRect(x: 0, y: 80, width: 1512, height: 870)

    @Test(arguments: [CGRect(x: 52, y: 24, width: 1460, height: 880),
                      CGRect(x: -2560, y: -520, width: 2560, height: 1420)])
    func defaultIgnoresOffCenterFieldsOnEveryDisplay(visible: CGRect) {
        let field = CGRect(x: visible.maxX - 300, y: visible.minY + 60, width: 200, height: 50)
        let origin = PillPlacement.origin(capsule: capsule, field: field, screen: visible)
        #expect(origin.x + capsule.width / 2 == visible.midX)
        #expect(origin.y == visible.minY + 20)
    }

    @Test func screenCenterUsesBothAxes() {
        let origin = PillPlacement.origin(capsule: capsule, field: nil, screen: screen, position: .center)
        #expect(origin.x + capsule.width / 2 == screen.midX)
        #expect(origin.y + capsule.height / 2 == screen.midY)
    }

    @Test func sitsCenteredAboveTheTextBox() {
        let field = CGRect(x: 500, y: 140, width: 700, height: 60)
        let origin = PillPlacement.origin(capsule: capsule, field: field, screen: screen, position: .field)
        #expect(origin.x + capsule.width / 2 == field.midX)
        #expect(origin.y == field.maxY + PillPlacement.gap)
    }

    @Test func climbsAsTheBoxGrows() {
        let short = PillPlacement.origin(capsule: capsule, field: CGRect(x: 500, y: 140, width: 700, height: 40), screen: screen, position: .field)
        let tall = PillPlacement.origin(capsule: capsule, field: CGRect(x: 500, y: 140, width: 700, height: 200), screen: screen, position: .field)
        #expect(tall.y - short.y == 160)
        #expect(tall.x == short.x)
    }

    @Test func staysOnTheScreenBesideAnEdge() {
        let origin = PillPlacement.origin(capsule: capsule, field: CGRect(x: 1480, y: 300, width: 30, height: 20), screen: screen, position: .field)
        #expect(origin.x + capsule.width == screen.maxX)
    }

    @Test(arguments: [
        nil,                                                // no text box
        CGRect(x: 0, y: 80, width: 1512, height: 800),      // a page-sized editor
        CGRect(x: 500, y: 900, width: 700, height: 30),     // no room above: a browser's address bar
        CGRect(x: 5000, y: 300, width: 700, height: 30),    // on another screen
        CGRect(x: 500, y: 300, width: 0, height: 0),        // the app reports no size
    ] as [CGRect?])
    func otherwiseSitsAtTheBottomCenter(field: CGRect?) {
        let origin = PillPlacement.origin(capsule: capsule, field: field, screen: screen, position: .field)
        #expect(origin == CGPoint(x: screen.midX - capsule.width / 2, y: screen.minY + PillPlacement.bottomInset))
    }

    @Test func flipsAccessibilityCoordinates() {
        let rect = PillPlacement.appKitRect(fromAccessibility: CGRect(x: 10, y: 900, width: 50, height: 20), primaryScreenHeight: 982)
        #expect(rect == CGRect(x: 10, y: 62, width: 50, height: 20))
    }
}
