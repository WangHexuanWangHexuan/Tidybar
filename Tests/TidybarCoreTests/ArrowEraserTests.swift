import XCTest
@testable import TidybarCore

final class ArrowEraserTests: XCTestCase {
    let w = 44, h = 60   // zone réelle : 22 × 30 points sur un écran Retina

    /// Dégradé rose proche du fond d'écran de la capture, avec un décalage de teinte.
    func background(tint: Int = 0) -> PixelGrid {
        var b: [UInt8] = []
        for y in 0..<h { for x in 0..<w {
            b += [UInt8(min(255, 200 + x / 2 + tint)), UInt8(90 + x + tint), UInt8(120 + y / 2 + tint), 255]
        } }
        return PixelGrid(width: w, height: h, bytes: b)!
    }
    /// Dessine « ou » par-dessus, en blanc ou en noir.
    func withArrow(_ g: PixelGrid, left: Bool, color: UInt8) -> PixelGrid {
        var g = g
        for start in [10, 22] { for k in -10...10 { for t in 0..<3 {
            let depth = abs(k)
            let x = (left ? start + depth : w - 1 - start - depth) + (left ? t : -t)
            let i = ((h / 2 + k) * w + x) * 4
            for c in 0..<3 { g.bytes[i + c] = color }
        } } }
        return g
    }
    func compose(_ patch: PixelGrid, over base: PixelGrid) -> PixelGrid {
        var out = base
        for i in 0..<(w * h) where patch.bytes[i * 4 + 3] == 255 { for c in 0..<3 { out.bytes[i * 4 + c] = patch.bytes[i * 4 + c] } }
        return out
    }
    func opaqueShare(_ p: PixelGrid) -> Double {
        Double((0..<(w * h)).filter { p.bytes[$0 * 4 + 3] == 255 }.count) / Double(w * h)
    }

    func testFlecheEffacee_blancheOuNoire_avecTeinte() throws {
        for color in [UInt8(255), 0] { for tint in [0, 12, -12] {
            let clean = background(tint: tint)
            let patch = try XCTUnwrap(ArrowEraser.patch(bar: withArrow(clean, left: true, color: color), wallpaper: background()))
            XCTAssertEqual(compose(patch, over: withArrow(clean, left: true, color: color)), clean, "couleur \(color), teinte \(tint)")
        } }
    }
    func testFlecheRetournee_effaceeAussi() throws {
        let patch = try XCTUnwrap(ArrowEraser.patch(bar: withArrow(background(), left: true, color: 255), wallpaper: background()))
        XCTAssertEqual(compose(patch, over: withArrow(background(), left: false, color: 255)), background())
    }
    func testAucunRectangle_leResteEstTransparent() throws {
        let patch = try XCTUnwrap(ArrowEraser.patch(bar: withArrow(background(), left: true, color: 255), wallpaper: background()))
        XCTAssertLessThan(opaqueShare(patch), 0.5)
        for i in [0, w - 1, (h - 1) * w, w * h - 1, 5 * w + w / 2] { XCTAssertEqual(patch.bytes[i * 4 + 3], 0) }   // coins et haut
    }
    func testEncre_couleurDeLaFleche() throws {
        for color in [UInt8(255), 0] {
            let ink = try XCTUnwrap(ArrowEraser.ink(bar: withArrow(background(tint: 8), left: true, color: color), wallpaper: background()))
            XCTAssertEqual([ink.r, ink.g, ink.b], [Int(color), Int(color), Int(color)])
        }
        XCTAssertNil(ArrowEraser.ink(bar: background(tint: 8), wallpaper: background()))   // pas de flèche
        XCTAssertNil(ArrowEraser.ink(bar: background(), wallpaper: PixelGrid(width: 1, height: 1, bytes: [0, 0, 0, 0])!))
    }
    func testPoints_centresSurLaFleche() {
        // Zone réelle : flèche x 973, largeur 18, donc zone 22 × 30. Points relevés : 12 pt de large, centre commun.
        let c = Dots.circles(in: CGRect(x: 0, y: 0, width: 22, height: 30))
        XCTAssertEqual(c.map(\.midX), [6.25, 11, 15.75])
        for r in c { XCTAssertEqual(r.midY, 15, accuracy: 0.001); XCTAssertEqual(r.width, 2.6) }
        XCTAssertEqual(c[2].maxX - c[0].minX, 12.1, accuracy: 0.001)
    }
    func testRienADessiner_ouImagesSansRapport() throws {
        let same = try XCTUnwrap(ArrowEraser.patch(bar: background(), wallpaper: background()))
        XCTAssertEqual(opaqueShare(same), 0)
        var noise = background()
        for i in 0..<(w * h) { for c in 0..<3 { noise.bytes[i * 4 + c] = i % 3 == 0 ? 0 : (i % 3 == 1 ? 128 : 255) } }
        XCTAssertNil(ArrowEraser.patch(bar: noise, wallpaper: background()))
        XCTAssertNil(ArrowEraser.patch(bar: background(), wallpaper: PixelGrid(width: 1, height: 1, bytes: [0, 0, 0, 0])!))
        XCTAssertNil(PixelGrid(width: 2, height: 2, bytes: [0]))
        XCTAssertEqual(ArrowEraser.median([]), 0)
    }
}
