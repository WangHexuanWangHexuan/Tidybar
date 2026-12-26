import XCTest
@testable import TidybarCore

final class ArrowLensTests: XCTestCase {
    /// Barre de `points` de haut, avec un dégradé en biais. `edge` : une matière plus claire descend jusqu'à cette ligne, comme au
    /// début de Mission Control. `fade` : opacité des icônes.
    func bar(points: Int = 33, scale: Int = 2, arrow: Bool = true, left: Bool = true, ink: Double = 232, fade: Double = 1,
             edge: Int = 0, base: Double = 110) -> PixelGrid {
        let w = 23 * scale, h = points * scale, s = Double(scale)
        var bytes: [UInt8] = []
        for y in 0..<h { for x in 0..<w {
            let back = [base + Double(x) / s + Double(y) / s / 2, base - 20 + Double(y) / s, base + 60 - Double(x) / s].map { y < edge ? ($0 + 255) / 2 : $0 }
            // Deux chevrons de 5,5 × 11,5 points, au trait de 1,7 point, un peu à gauche du milieu, comme sur la vraie barre.
            var cover = 0.0
            for tip in [5.1, 11.6] {
                let px = left ? (Double(x) + 0.5) / s : 23 - (Double(x) + 0.5) / s, py = abs((Double(y) + 0.5) / s - Double(points) / 2)
                let away = py <= 5.4 ? abs(px - tip - py) / 2.0.squareRoot() : hypot(px - tip - 5.4, py - 5.4)
                cover = max(cover, min(1, max(0, (0.85 - away) * s + 0.5)))
            }
            for c in 0..<3 { bytes.append(UInt8((back[c] + (ink - back[c]) * (arrow ? cover * fade : 0)).rounded())) }
            bytes.append(255)
        } }
        return PixelGrid(width: w, height: h, bytes: bytes)!
    }

    /// Ce que macOS fait d'une carte : chaque pixel prend la couleur d'un autre, au dosage voulu.
    func apply(_ map: PixelGrid, amount: Double, middle: Double = 0, scale: Int, source: PixelGrid) -> PixelGrid {
        var out = source
        let w = source.width, h = source.height
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let sx = Double(x) + (Double(map.bytes[i]) / 255 - middle) * amount * Double(scale)
            let sy = Double(y) - (Double(map.bytes[i + 1]) / 255 - middle) * amount * Double(scale)
            let x0 = min(max(sx, 0), Double(w - 1)), y0 = min(max(sy, 0), Double(h - 1)), xi = min(Int(x0), w - 2), yi = min(Int(y0), h - 2)
            let share = Double(map.bytes[i + 2]) / 255
            for c in 0..<3 {
                func at(_ a: Int, _ b: Int) -> Double { Double(source.bytes[(b * w + a) * 4 + c]) }
                let fx = x0 - Double(xi), fy = y0 - Double(yi)
                let moved = (at(xi, yi) * (1 - fx) + at(xi + 1, yi) * fx) * (1 - fy) + (at(xi, yi + 1) * (1 - fx) + at(xi + 1, yi + 1) * fx) * fy
                out.bytes[i + c] = UInt8((moved * share + Double(source.bytes[i + c]) * (1 - share)).rounded())
            }
        } }
        return out
    }
    /// Les couches, posées comme dans `LensView` : chacune voit ce que celles du dessous ont dessiné.
    func through(_ lens: ArrowLens, _ bar: PixelGrid) -> PixelGrid {
        let scale = Int(lens.scale), reach = Double(ArrowLens.sideReach)
        let dotted = lens.ink.map { apply($0, amount: Double(ArrowLens.inkReach), middle: 0.5, scale: scale, source: bar) } ?? bar
        return apply(lens.right, amount: reach, scale: scale, source: apply(lens.left, amount: -reach, scale: scale, source: dotted))
    }
    /// Ce qu'on veut voir : le fond sans flèche, et trois points de la couleur du trait.
    func ideal(_ lens: ArrowLens, _ empty: PixelGrid, ink: Double) -> PixelGrid {
        var out = empty
        let scale = Double(lens.scale)
        for i in 0..<out.width * out.height {
            let part = Dots.circles(around: lens.center).map { c -> Double in
                let away = hypot((Double(i % out.width) + 0.5) / scale - Double(c.midX), (Double(i / out.width) + 0.5) / scale - Double(c.midY))
                return min(1, max(0, (Double(c.width) / 2 - away) * scale + 0.5))
            }.max()!
            for c in 0..<3 { out.bytes[i * 4 + c] = UInt8((Double(out.bytes[i * 4 + c]) * (1 - part) + ink * part).rounded()) }
        }
        return out
    }
    func worst(_ a: PixelGrid, _ b: PixelGrid) -> Int { zip(a.bytes, b.bytes).map { abs(Int($0) - Int($1)) }.max()! }
    func colors(_ g: PixelGrid, of lens: ArrowLens) -> [[Int]] {
        Dots.circles(around: lens.center).map { c in
            let i = (Int(c.midY * lens.scale) * g.width + Int(c.midX * lens.scale)) * 4
            return (0..<3).map { Int(g.bytes[i + $0]) }
        }
    }

    func lens(_ photo: PixelGrid, scale: Int = 2, dots: Bool = true) throws -> ArrowLens {
        try XCTUnwrap(ArrowLens(bar: photo, scale: CGFloat(scale), axis: 11.5, dots: dots))
    }

    func testFlecheEffacee_etPointsDeSaCouleur() throws {
        for (points, scale, ink) in [(33, 2, 232.0), (33, 2, 10), (24, 2, 232), (24, 1, 232), (37, 2, 0), (33, 3, 255)] {
            let photo = bar(points: points, scale: scale, ink: ink), empty = bar(points: points, scale: scale, arrow: false)
            let bare = try lens(photo, scale: scale, dots: false), full = try lens(photo, scale: scale)
            XCTAssertNil(bare.ink)
            XCTAssertEqual(full.center.x, 11.5)
            XCTAssertEqual(full.center.y, CGFloat(points) / 2, accuracy: 0.6)
            XCTAssertLessThanOrEqual(worst(through(bare, photo), empty), 6, "\(points) \(scale) \(ink)")
            for dot in colors(through(full, photo), of: full) { for c in dot { XCTAssertEqual(Double(c), ink, accuracy: scale == 1 ? 60 : 12) } }
            if scale > 1 { XCTAssertLessThanOrEqual(worst(through(full, photo), ideal(full, empty, ink: ink)), 16, "\(points) \(scale) \(ink)") }
        }
    }
    /// Les cartes sont faites une fois pour toutes : elles doivent rester justes quand la barre change.
    func testLesMemesCartesSuiventLaBarre() throws {
        let bare = try lens(bar(), dots: false), full = try lens(bar())
        for fade in [0.7, 0.3, 0] {   // les icônes s'effacent
            let now = bar(fade: fade, base: 150)
            XCTAssertLessThanOrEqual(worst(through(bare, now), bar(arrow: false, base: 150)), 6)
            for dot in colors(through(full, now), of: full) { XCTAssertEqual(Double(dot[1]), 145 + (232 - 145) * fade, accuracy: 14) }
        }
        let turned = bar(left: false)   // dépliée, la flèche se retourne
        XCTAssertLessThanOrEqual(worst(through(bare, turned), bar(arrow: false)), 6)
        for dot in colors(through(full, turned), of: full) { for c in dot { XCTAssertEqual(c, 232, accuracy: 12) } }
        for edge in [20, 30, 35] {   // la matière de Mission Control descend sur la barre, avec un bord bien net
            XCTAssertLessThanOrEqual(worst(through(bare, bar(edge: edge)), bar(arrow: false, edge: edge)), 6)
        }
    }
    func testVerification() throws {
        let photo = bar(), bare = try lens(photo, dots: false), full = try lens(photo)
        XCTAssertEqual(full.result(bar: photo, seen: through(full, photo))?.isRight, true)
        XCTAssertEqual(full.result(bar: photo, seen: through(bare, photo))?.isRight, false)   // pas de points
        XCTAssertEqual(bare.result(bar: photo, seen: through(bare, photo))?.isRight, true)
        XCTAssertEqual(full.result(bar: photo, seen: photo)?.isRight, false)                   // la flèche est encore là
        XCTAssertNil(full.result(bar: photo, seen: PixelGrid(width: 1, height: 1, bytes: [0, 0, 0, 0])!))
        XCTAssertNil(full.result(bar: bar(arrow: false), seen: bar(arrow: false)))             // barre cachée : on ne sait pas
        XCTAssertEqual(bare.result(bar: photo, seen: photo)?.description.hasPrefix("flèche "), true)
    }
    /// Une photo prise pendant que la flèche glisse ferait viser les points à côté du trait.
    func testLaFlecheGlisseEncore() throws {
        let photo = bar(), settled = try lens(photo)
        var early = photo
        for y in 0..<photo.height { for x in 0..<photo.width - 2 { for c in 0..<4 {   // un point plus à droite
            early.bytes[(y * photo.width + x + 2) * 4 + c] = photo.bytes[(y * photo.width + x) * 4 + c]
        } } }
        XCTAssertTrue(settled.isStill(since: settled))
        XCTAssertFalse(settled.isStill(since: try lens(early)))
    }
    func testPasDeFleche() {
        XCTAssertNil(ArrowLens(bar: bar(arrow: false), scale: 2, axis: 11.5))
        XCTAssertNil(ArrowLens(bar: bar(), scale: 0, axis: 11.5))
        XCTAssertNil(ArrowLens(bar: bar(), scale: 2, axis: 15))   // elle glisse encore vers sa place
        XCTAssertNil(ArrowLens(bar: PixelGrid(width: 1, height: 1, bytes: [0, 0, 0, 0])!, scale: 2, axis: 11.5))
        var noise = bar(arrow: false)
        for i in 0..<(noise.width * noise.height) { for c in 0..<3 { noise.bytes[i * 4 + c] = i % 3 == 0 ? 0 : (i % 3 == 1 ? 128 : 255) } }
        XCTAssertNil(ArrowLens(bar: noise, scale: 2, axis: 11.5))
    }
}
