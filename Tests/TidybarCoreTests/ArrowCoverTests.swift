import XCTest
@testable import TidybarCore

final class ArrowCoverTests: XCTestCase {
    func testZoneCouverte() {
        // Flèche relevée sur le Mac : x 973, y 1, 18 × 30.
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: CGRect(x: 973, y: 1, width: 18, height: 30)),
                       CGRect(x: 971, y: 1, width: 22, height: 30))
        // Coordonnées fractionnaires : on englobe toujours (jamais un pixel de flèche visible).
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: CGRect(x: 904.5, y: 0.5, width: 18, height: 30.2)),
                       CGRect(x: 902, y: 0, width: 23, height: 31))
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: CGRect(x: 10, y: 0, width: 18, height: 30), padding: 0),
                       CGRect(x: 10, y: 0, width: 18, height: 30))
    }
    func testZoneCouverte_surToutLaHauteurDeLaBarre() {
        let bar = CGRect(x: 0, y: 0, width: 1470, height: 33), arrow = CGRect(x: 1028, y: 1, width: 18, height: 30)
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: arrow, bar: bar), CGRect(x: 1026, y: 0, width: 22, height: 33))
        // Barre d'un autre écran, ou lecture ratée : ne pas en tenir compte.
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: arrow, bar: bar.offsetBy(dx: 0, dy: -1080)), CGRect(x: 1026, y: 1, width: 22, height: 30))
        XCTAssertEqual(ArrowCoverGeometry.coverRect(indicator: arrow, bar: .zero), CGRect(x: 1026, y: 1, width: 22, height: 30))
    }
    func testConversionCocoa() {
        XCTAssertEqual(ArrowCoverGeometry.cocoaFrame(fromCG: CGRect(x: 971, y: 1, width: 22, height: 30), primaryHeight: 956),
                       CGRect(x: 971, y: 925, width: 22, height: 30))
        XCTAssertEqual(ArrowCoverGeometry.cocoaFrame(fromCG: CGRect(x: 0, y: -1080, width: 30, height: 24), primaryHeight: 956),
                       CGRect(x: 0, y: 2012, width: 30, height: 24))   // écran au-dessus
    }
    func testRelatifALEcran() {
        XCTAssertEqual(ArrowCoverGeometry.displayLocal(CGRect(x: 971, y: 1, width: 22, height: 30), displayOrigin: .zero),
                       CGRect(x: 971, y: 1, width: 22, height: 30))
        XCTAssertEqual(ArrowCoverGeometry.displayLocal(CGRect(x: 2000, y: -1079, width: 22, height: 30),
                                                       displayOrigin: CGPoint(x: 1470, y: -1080)),
                       CGRect(x: 530, y: 1, width: 22, height: 30))
    }
}
