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

    /// Places de la flèche relevées sur un film à 60 images par seconde, le 30 décembre : elle est partie de 1013,4 vers 1048,6.
    func testRessort_suitLaFlecheDeMacOS() {
        let seen = [1020.90, 0, 1027.08, 1030.08, 1032.86, 1035.45, 1037.75, 1039.79, 1041.58, 1043.08, 1044.32, 1045.37, 1046.21, 1046.89, 1047.42, 1047.81,
                    1048.13, 1048.32, 1048.49, 1048.58, 1048.62, 1048.63]
        for (n, x) in seen.enumerated() where x > 0 {
            XCTAssertEqual(1013.37 + 35.25 * BarSpring.progress(after: 0.061 + Double(n) / 60), x, accuracy: 0.3)
        }
        XCTAssertEqual(BarSpring.progress(after: -1), 0)
    }
    func testRessort_attendQueToutSoitPose() {
        for distance in [35.0, 250, 700] {
            let end = BarSpring.settling(distance)
            for step in 0..<60 { XCTAssertLessThan(abs(BarSpring.progress(after: end + Double(step) / 60) - 1) * distance, 0.25) }
        }
        XCTAssertEqual(BarSpring.settling(700), 0.76, accuracy: 0.01)
        XCTAssertEqual(BarSpring.settling(0.01), 0)
    }
}
