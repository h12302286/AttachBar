import Testing
import CoreGraphics
@testable import AttachBarCore

@Suite struct PanelPlacementTests {
    let screen = CGRect(x: 0, y: 80, width: 1440, height: 800)   // sichtbarer Bereich über dem Dock

    @Test func belowSelectionWhenThereIsRoom() {
        let f = PanelPlacement.frame(size: CGSize(width: 400, height: 300), anchor: CGRect(x: 200, y: 700, width: 300, height: 20), visible: screen)
        #expect(f.maxY == 706)
        #expect(f.minX == 186)
    }

    @Test func aboveSelectionNearTheDock() {
        let f = PanelPlacement.frame(size: CGSize(width: 400, height: 300), anchor: CGRect(x: 200, y: 150, width: 300, height: 20), visible: screen)
        #expect(f.minY == 164)
        #expect(f.maxY <= screen.maxY - 4)
    }

    @Test func tallCardStaysInsideTheVisibleArea() {
        // Markierung in der Mitte, Karte passt weder darunter noch darüber
        let f = PanelPlacement.frame(size: CGSize(width: 500, height: 600), anchor: CGRect(x: 100, y: 450, width: 900, height: 60), visible: screen)
        #expect(f.minY >= screen.minY + 4)
        #expect(f.maxY <= screen.maxY - 4)
        #expect(f.maxX <= screen.maxX - 4)
    }

    @Test func tallerThanTheScreenKeepsTheTopVisible() {
        let f = PanelPlacement.frame(size: CGSize(width: 500, height: 900), anchor: CGRect(x: 100, y: 300, width: 200, height: 20), visible: screen)
        #expect(f.maxY == screen.maxY - 4)
    }
}
