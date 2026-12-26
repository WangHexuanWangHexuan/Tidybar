import XCTest
@testable import TidybarCore

final class GlyphTests: XCTestCase {
    let w = 40, h = 30
    /// Fond d'écran en dégradé, comme derrière la vraie barre.
    func back(_ x: Int, _ y: Int) -> [Int] { [90 + x * 2, 60 + y, 170 - x] }
    func grid(_ pixel: (Int, Int) -> [Int]) -> PixelGrid {
        var bytes: [UInt8] = []
        for y in 0..<h { for x in 0..<w { bytes += pixel(x, y).map { UInt8(min(255, max(0, $0))) } + [255] } }
        return PixelGrid(width: w, height: h, bytes: bytes)!
    }
    /// `ink` : couleur et opacité du dessin à cet endroit. `tint` : décalage de la barre sur le fond.
    func extract(tint: Int = 0, _ ink: @escaping (Int, Int) -> ([Int], Double)?) -> Glyph? {
        let bar = grid { x, y in
            let b = self.back(x, y).map { $0 + tint }
            guard let (color, alpha) = ink(x, y) else { return b }
            return (0..<3).map { Int((Double(color[$0]) * alpha + Double(b[$0]) * (1 - alpha)).rounded()) }
        }
        return Glyph.extract(bar: bar, wallpaper: grid { self.back($0, $1) })
    }
    func inside(_ x: Int, _ y: Int) -> Bool { (12..<24).contains(x) && (8..<20).contains(y) }

    func testIconeBlancheOuNoire_uneSeuleCouleur_rognee() {
        for (color, tint) in [([255, 255, 255], 0), ([0, 0, 0], 0), ([255, 255, 255], 9)] {
            let glyph = extract(tint: tint) { x, y in self.inside(x, y) ? (color, x == 12 ? 0.5 : 1) : nil }
            XCTAssertEqual(glyph?.image.width, 12); XCTAssertEqual(glyph?.image.height, 12)
            XCTAssertEqual(glyph?.isTemplate, true)
            XCTAssertEqual(glyph?.image.bytes[4 * 6 + 3], 255)                              // plein
            XCTAssertEqual(Double(glyph?.image.bytes[3] ?? 0), 128, accuracy: 8)            // bord adouci
        }
    }
    func testIconeEnCouleur_gardeSesCouleurs() {
        let glyph = extract { x, y in self.inside(x, y) ? (x < 18 ? [255, 0, 0] : [0, 0, 255], 1) : nil }
        XCTAssertEqual(glyph?.isTemplate, false)
        XCTAssertEqual(glyph.map { Array($0.image.bytes[4..<8]) }, [255, 0, 0, 255])
    }
    /// Une tasse : contour noir, vide ou pleine de blanc. Les deux dessins doivent se distinguer.
    func testTasse_pleineEtVide_seDistinguent() {
        func cup(full: Bool) -> Glyph? {
            extract { x, y in
                guard self.inside(x, y) else { return nil }
                let edge = x == 12 || x == 23 || y == 8 || y == 19
                return edge ? ([0, 0, 0], 1) : full ? ([0, 0, 0], 1) : nil
            }
        }
        XCTAssertNotNil(cup(full: true)); XCTAssertNotNil(cup(full: false))
        XCTAssertNotEqual(cup(full: true), cup(full: false))
    }
    /// Même dessin un peu plus clair ou un peu plus foncé : rien n'a changé. Tasse vidée : si.
    func testComparer_ignoreLesPetitsEcarts() {
        func cup(full: Bool, ink: Int = 0) -> Glyph? {
            extract { x, y in
                guard self.inside(x, y) else { return nil }
                return x == 12 || x == 23 || y == 8 || y == 19 || full ? ([ink, ink, ink], 1) : nil
            }
        }
        let full = cup(full: true)!, empty = cup(full: false)!
        XCTAssertFalse(full.differs(from: full))
        XCTAssertFalse(full.differs(from: cup(full: true, ink: 12)!))
        XCTAssertTrue(full.differs(from: empty)); XCTAssertTrue(empty.differs(from: full))
    }
    /// Une tasse aux traits fins, décalée de `shift` point : ses bords tombent alors entre deux points de l'écran.
    func cup(full: Bool, shift: Double = 0, color: [Int] = [255, 255, 255]) -> Glyph {
        func covers(_ from: Double, _ to: Double, _ x: Int) -> Double { max(0, min(to, Double(x + 1)) - max(from, Double(x))) }
        return extract { x, y in
            guard (6..<26).contains(y) else { return nil }
            let left = 5 + shift, right = 33 + shift
            let whole = covers(left, right, x), hollow = covers(left + 2.5, right - 2.5, x)
            let ink = full || y < 8 || y >= 24 ? whole : whole - hollow
            return ink > 0 ? (color, ink) : nil
        }!
    }
    /// Pour savoir si un clic s'est perdu : la même tasse, à peine déplacée, n'a pas changé ; pleine ou vide, si, même déplacée.
    func testChangement_uneTassePleineOuVide_pasUnDemiPointDeGlissement() {
        for full in [true, false] {
            XCTAssertEqual(cup(full: full).change(from: cup(full: full)), 0)
            for shift in [0.25, 0.5, 0.75, 1, 1.5] {
                XCTAssertLessThan(cup(full: full).change(from: cup(full: full, shift: shift)), 0.2, "pleine \(full), \(shift)")
                XCTAssertGreaterThan(cup(full: full).change(from: cup(full: full == false, shift: shift)), 0.4, "pleine \(full), \(shift)")
                XCTAssertFalse(cup(full: full).hasFlipped(from: cup(full: full, shift: shift)))
                XCTAssertTrue(cup(full: full).hasFlipped(from: cup(full: full == false, shift: shift)))
            }
        }
        XCTAssertTrue(cup(full: false).differs(from: cup(full: false, shift: 0.5)))   // l'autre comparaison, elle, s'y tromperait
    }
    func testChangement_couleurOuTaille() {
        XCTAssertGreaterThan(cup(full: true, color: [230, 30, 30]).change(from: cup(full: true, color: [30, 200, 30])), 0.4)
        let wide = extract { x, y in (2..<38).contains(x) && (8..<20).contains(y) ? ([255, 255, 255], 1) : nil }!
        XCTAssertEqual(cup(full: true).change(from: wide), 1)
    }
    /// « ☁ 4 °C » : garder le nuage. Un mot ou un chiffre seul n'est pas un dessin.
    func testDessinSuiviDUnTexte() {
        func row(_ parts: [Range<Int>], y: Range<Int> = 8..<20) -> Glyph? {
            extract { x, line in parts.contains { $0.contains(x) } && y.contains(line) ? ([255, 255, 255], 1) : nil }
        }
        let cloud = row([4..<20, 26..<30, 32..<36])?.leadingIcon(maxWidth: 28, gap: 5)
        XCTAssertEqual(cloud?.image.width, 16); XCTAssertEqual(cloud?.image.height, 12); XCTAssertEqual(cloud?.isTemplate, true)
        XCTAssertNil(row([4..<10, 16..<30])?.leadingIcon(maxWidth: 28, gap: 5))            // un chiffre
        XCTAssertNil(row([2..<26, 32..<38], y: 10..<18)?.leadingIcon(maxWidth: 28, gap: 5)) // un mot
        XCTAssertNil(row([4..<20])?.leadingIcon(maxWidth: 28, gap: 5))                     // rien après
    }
    /// Barre opaque : le fond d'écran n'a rien à voir, la couleur unie de la barre suffit.
    func testBarreOpaque_sansFondDEcran() {
        let bar = grid { x, y in self.inside(x, y) ? [255, 255, 255] : [40, 40, 44] }
        XCTAssertNil(Glyph.extract(bar: bar, wallpaper: grid { x, y in [(x * 37 + y * 91) % 256, (x * 53) % 256, (y * 71) % 256] }))
        let glyph = Glyph.extract(fromPlainBar: bar)
        XCTAssertEqual(glyph?.image.width, 12); XCTAssertEqual(glyph?.image.height, 12); XCTAssertEqual(glyph?.isTemplate, true)
        XCTAssertNil(Glyph.extract(fromPlainBar: grid { self.back($0, $1) }))   // un vrai fond d'écran n'est pas uni
        XCTAssertNil(Glyph.extract(fromPlainBar: grid { _, _ in [40, 40, 44] }))
    }
    /// En plein écran, macOS laisse vide la place de certaines icônes : du noir, à un cheveu près.
    func testPlaceVide_barreUnieEtRienDedans() {
        XCTAssertTrue(Glyph.isBlank(grid { _, _ in [0, 0, 0] }))
        XCTAssertTrue(Glyph.isBlank(grid { x, y in [(x + y) % 3, 0, x % 2] }))
        XCTAssertFalse(Glyph.isBlank(grid { x, y in self.inside(x, y) ? [255, 255, 255] : [0, 0, 0] }))
        XCTAssertFalse(Glyph.isBlank(grid { x, y in x == 20 && y == 10 ? [0, 0, 90] : [0, 0, 0] }), "un seul point suffit")
        XCTAssertFalse(Glyph.isBlank(grid { self.back($0, $1) }), "un fond d'écran n'est pas vide")
    }
    func testRienDeDessine_ouMauvaisFond() {
        XCTAssertNil(extract { _, _ in nil })
        XCTAssertNil(Glyph.extract(bar: grid { x, y in [(x * 37 + y * 91) % 256, (x * 53) % 256, (y * 71) % 256] }, wallpaper: grid { self.back($0, $1) }))
    }
}
