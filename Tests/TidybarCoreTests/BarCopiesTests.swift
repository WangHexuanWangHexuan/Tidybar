import XCTest
@testable import TidybarCore

/// Trois bureaux, comme sur le Mac de l'utilisateur : macOS ne donne pas leurs copies de la barre dans l'ordre des bureaux.
final class BarCopiesTests: XCTestCase {
    let agent: Int32 = 1071, tidy: Int32 = 44536

    /// Une copie : notre icône et la flèche.
    func copy(_ id: String, own: CGFloat, arrow: CGFloat) -> AXNode {
        let icon = AXNode(role: "AXApplication", title: "Tidybar", pid: tidy)
        return AXNode(role: "AXWindow", identifier: id, frame: CGRect(x: 0, y: 0, width: 1470, height: 33), pid: agent, children: [
            AXNode(role: "AXGroup", frame: CGRect(x: own, y: 0, width: 211, height: 33), pid: agent, children: [icon]),
            AXNode(role: "AXButton", identifier: "menu-bar-overflow-indicator", frame: CGRect(x: arrow, y: 1, width: 18, height: 30), pid: agent),
        ])
    }
    func bar(_ copies: [AXNode]) -> AXNode { AXNode(role: "AXApplication", title: "MenuBarAgent", pid: agent, children: copies) }
    func arrow(_ copies: BarCopies, _ desktop: UInt64, _ bar: AXNode) -> CGFloat? {
        copies.copy(of: desktop, in: bar, ownPID: tidy, ownName: "Tidybar").flatMap { OverflowModel.arrowFrame(in: $0)?.minX }
    }

    func testToutesPareilles_nImporteLaquelleConvient() {
        let same = bar([copy("a", own: 834, arrow: 1028), copy("b", own: 834, arrow: 1028), copy("c", own: 834, arrow: 1028)])
        var copies = BarCopies()
        copies.learn(3, in: same, ownAt: 939.5, ownPID: tidy, ownName: "Tidybar")   // rien ne les distingue : ne rien retenir
        XCTAssertEqual(copies, BarCopies())
        for desktop: UInt64 in [3, 923, 4] { XCTAssertEqual(arrow(copies, desktop, same), 1028) }
    }

    func testDeLongsMenusDansUnBureau_onNeDevinePas() {
        let mixed = bar([copy("a", own: 834, arrow: 1028), copy("b", own: 900, arrow: 1094), copy("c", own: 834, arrow: 1028)])
        XCTAssertNil(arrow(BarCopies(), 4, mixed))
    }

    func testBureauVisite_saCopieEstRetenue_etLesAutresAussi() {
        let mixed = bar([copy("a", own: 834, arrow: 1028), copy("b", own: 900, arrow: 1094), copy("c", own: 834, arrow: 1028)])
        var copies = BarCopies()
        copies.learn(4, in: mixed, ownAt: 1005.5, ownPID: tidy, ownName: "Tidybar")
        XCTAssertEqual(arrow(copies, 4, mixed), 1094)
        XCTAssertEqual(arrow(copies, 3, mixed), 1028)   // celles qui restent sont pareilles
        XCTAssertEqual(arrow(copies, 923, mixed), 1028)
        // Ses menus redeviennent courts : c'est toujours sa copie, où que macOS la mette dans la liste.
        let later = bar([copy("c", own: 834, arrow: 1028), copy("a", own: 700, arrow: 894), copy("b", own: 834, arrow: 1028)])
        XCTAssertEqual(arrow(copies, 4, later), 1028)
    }

    func testCopieReprise_parUnAutreBureau() {
        let mixed = bar([copy("a", own: 834, arrow: 1028), copy("b", own: 900, arrow: 1094)])
        var copies = BarCopies()
        copies.learn(4, in: mixed, ownAt: 1005.5, ownPID: tidy, ownName: "Tidybar")
        copies.learn(3, in: mixed, ownAt: 1005.5, ownPID: tidy, ownName: "Tidybar")   // on s'était trompé
        XCTAssertEqual(arrow(copies, 3, mixed), 1094)
        XCTAssertEqual(arrow(copies, 4, mixed), 1028)
    }

    func testCopieDisparue_etCopiesSansIdentite() {
        let two = bar([copy("a", own: 834, arrow: 1028), copy("b", own: 900, arrow: 1094)]), nameless = bar([copy("", own: 834, arrow: 1028), copy("", own: 900, arrow: 1094)])
        var copies = BarCopies()
        copies.learn(4, in: two, ownAt: 1005.5, ownPID: tidy, ownName: "Tidybar")
        XCTAssertEqual(arrow(copies, 4, bar([copy("a", own: 834, arrow: 1028)])), 1028)   // MenuBarAgent relancé : il n'en reste qu'une
        copies.learn(3, in: nameless, ownAt: 939.5, ownPID: tidy, ownName: "Tidybar")
        XCTAssertNil(arrow(copies, 3, nameless))
    }
}
