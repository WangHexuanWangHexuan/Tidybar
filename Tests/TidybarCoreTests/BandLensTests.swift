import XCTest
@testable import TidybarCore

final class BandLensTests: XCTestCase {
    /// Barre de 60 points de large, au fond en biais, avec une pastille foncée, un texte clair et une flèche. `base` : clarté du fond. `panel` : une
    /// liste ou une app est ouverte, et le bord de son verre recouvre les 2,5 derniers points (relevé réel du 26 décembre). `strip` : première image de
    /// Mission Control, dont la bande claire n'a encore changé que 2 points en haut.
    func bar(points: Int = 33, scale: Int = 2, icons: Bool = true, base: Double = 110, panel: Bool = false, strip: Bool = false) -> PixelGrid {
        let w = 60 * scale, h = points * scale, s = Double(scale)
        var bytes: [UInt8] = []
        for y in 0..<h { for x in 0..<w {
            let px = (Double(x) + 0.5) / s, py = (Double(y) + 0.5) / s, middle = Double(points) / 2
            var color = [base + px + py / 2, base - 20 + py, base + 60 - px]
            if icons, px > 3, px < 28, abs(py - middle) < middle - 4.5 { color = [56, 61, 63] }
            if icons, px > 34, px < 44, abs(py - middle) < 6 { color = [240, 240, 240] }
            if icons, px > 48, abs(py - middle) < 5.75, abs(px - 50 - abs(py - middle)) < 1.2 { color = [0, 0, 0] }
            if panel, py > Double(points) - 2.5 { color = [255, 241, 214] }
            if strip, py < 2 { color = [255, 241, 214] }
            bytes += color.map { UInt8($0.rounded()) } + [255]
        } }
        return PixelGrid(width: w, height: h, bytes: bytes)!
    }
    /// La carte, dont seule la colonne `center` est étirée. Comme macOS, qui la mélange alors à ses voisines.
    func wide(_ map: PixelGrid, _ center: CGRect, _ width: Int) -> PixelGrid {
        let side = Int((center.minX * CGFloat(map.width)).rounded()), middle = Double(width - 2 * side)
        var bytes: [UInt8] = []
        for y in 0..<map.height { for x in 0..<width {
            var at = Double(x)
            if x >= width - side { at = Double(map.width - width + x) } else if x >= side { at = Double(side) + (Double(x - side) + 0.5) / middle - 0.5 }
            let left = Int(at.rounded(.down)), part = at - Double(left), right = min(left + 1, map.width - 1)
            for c in 0..<4 {
                let a = Double(map.bytes[(y * map.width + left) * 4 + c]), b = Double(map.bytes[(y * map.width + right) * 4 + c])
                bytes.append(UInt8((a + (b - a) * part).rounded()))
            }
        } }
        return PixelGrid(width: width, height: map.height, bytes: bytes)!
    }
    func through(_ lens: BandLens, _ bar: PixelGrid) -> PixelGrid {
        let help = ArrowLensTests(), scale = Int(lens.scale), reach = Double(lens.reach)
        let first = help.apply(wide(lens.top, lens.center, bar.width), amount: reach, scale: scale, source: bar)
        return help.apply(wide(lens.bottom, lens.center, bar.width), amount: -reach, scale: scale, source: first)
    }

    func testToutDisparait_etLeFondReste() throws {
        for (points, scale) in [(33, 2), (32, 2), (37, 2), (33, 3)] { for base in [40.0, 110, 170] {
            let lens = try XCTUnwrap(BandLens(height: CGFloat(points), scale: CGFloat(scale)))
            let photo = bar(points: points, scale: scale, base: base), seen = through(lens, photo)
            XCTAssertLessThanOrEqual(ArrowLensTests().worst(seen, bar(points: points, scale: scale, icons: false, base: base)), 4, "\(points) \(scale) \(base)")
            for (panel, strip) in [(true, false), (false, true)] {
                let edge = through(lens, bar(points: points, scale: scale, base: base, panel: panel, strip: strip))
                XCTAssertLessThanOrEqual(ArrowLensTests().worst(edge, bar(points: points, scale: scale, icons: false, base: base, panel: panel, strip: strip)), 4)
            }
            XCTAssertGreaterThan(BandLens.remains(in: photo, scale: CGFloat(scale)), 40)
            XCTAssertLessThan(BandLens.remains(in: seen, scale: CGFloat(scale)), 6)
        } }
    }
    /// Pendant Mission Control, un bord horizontal du fond traverse la barre : le cache doit le montrer à sa vraie hauteur, sans laisser voir d'icône.
    func testMissionControl_leBordResteDroit() throws {
        let help = ArrowLensTests(), scale = 2, w = 120 * scale, h = 33 * scale
        for edge in [6, 20, 33, 50, 62] {
            func photo(icons: Bool) -> PixelGrid {
                var bytes: [UInt8] = []
                for y in 0..<h { for x in 0..<w {
                    var color = y < edge ? [190.0 - Double(x) / 4, 200, 110 + Double(x) / 4] : [100 - Double(x) / 4, 110, 50 + Double(x) / 4]
                    if icons, x > 16, x < w - 16, y > 9, y < h - 9, (x / 12) % 2 == 0 { color = [250, 250, 250] }
                    bytes += color.map { UInt8($0.rounded()) } + [255]
                } }
                return PixelGrid(width: w, height: h, bytes: bytes)!
            }
            let lens = try XCTUnwrap(SideLens(width: 120, scale: CGFloat(scale))), reach = Double(lens.reach)
            func tall(_ map: PixelGrid) -> PixelGrid { PixelGrid(width: map.width, height: h, bytes: (0..<h).flatMap { _ in map.bytes })! }
            let first = help.apply(tall(lens.left), amount: -reach, scale: scale, source: photo(icons: true))
            let seen = help.apply(tall(lens.right), amount: reach, scale: scale, source: first)
            XCTAssertLessThanOrEqual(help.worst(seen, photo(icons: false)), 3, "bord à \(edge)")
        }
        XCTAssertNil(SideLens(width: 15, scale: 2))
    }
    /// Au bord, le cache n'est pas de la couleur exacte du fond : il doit y venir peu à peu.
    func testBordsFondus() throws {
        let lens = try XCTUnwrap(BandLens(height: 33, scale: 2)), map = lens.top
        XCTAssertEqual(lens.center, CGRect(x: 5.0 / 11, y: 0, width: 1.0 / 11, height: 1))
        for row in [9, 33, 57] {
            let kept = (0..<map.width).map { column -> Double in
                let i = (row * map.width + column) * 4 + 2
                return (1 - Double(map.bytes[i]) / 255) * (1 - Double(lens.bottom.bytes[i]) / 255)
            }
            for (now, wanted) in zip(kept, [0.875, 0.625, 0.375, 0.125, 0, 0, 0, 0.125, 0.375, 0.625, 0.875]) { XCTAssertEqual(now, wanted, accuracy: 0.01) }
        }
        XCTAssertTrue((0..<map.width).allSatisfy { map.bytes[$0 * 4 + 2] == 0 })   // et rien sur les rangées d'où vient le fond
    }
    /// Les « … » prennent la couleur des autres icônes, que l'utilisateur soit sur cet écran ou sur l'autre, où elles pâlissent.
    func testIconesClairesOuFoncees() throws {
        func icons(_ ink: Double, over base: Double, strength: Double = 1, count: Int = 3) -> PixelGrid {
            var photo = bar(icons: false, base: base)
            for y in 22..<44 { for icon in 0..<count { for x in (10 + icon * 30)..<(24 + icon * 30) where (x + y) % 5 != 0 { for c in 0..<3 {
                let i = (y * photo.width + x) * 4 + c
                photo.bytes[i] = UInt8(Double(photo.bytes[i]) * (1 - strength) + ink * strength)
            } } } }
            return photo
        }
        XCTAssertEqual(BandLens.hasLightIcons(icons(255, over: 60), scale: 2), true)
        XCTAssertEqual(BandLens.hasLightIcons(icons(255, over: 60, strength: 0.45), scale: 2), true)
        XCTAssertEqual(BandLens.hasLightIcons(icons(0, over: 170), scale: 2), false)
        XCTAssertEqual(BandLens.hasLightIcons(icons(0, over: 170, strength: 0.45), scale: 2), false)
        XCTAssertNil(BandLens.hasLightIcons(bar(icons: false), scale: 2))
        XCTAssertNil(BandLens.hasLightIcons(icons(255, over: 60, count: 0), scale: 2))
        let part = try XCTUnwrap(bar().columns(68..<88))
        XCTAssertEqual([part.width, part.height], [20, 66])
        XCTAssertEqual(Array(part.bytes[0..<4]), Array(bar().bytes[68 * 4..<69 * 4]))
        XCTAssertNil(bar().columns(500..<600))
    }
    func testBarreTropPetite() {
        XCTAssertNil(BandLens(height: 10, scale: 2))
        XCTAssertNil(BandLens(height: 33, scale: 0))
    }
    func testBordGauche() {
        func start(_ menus: CGFloat?, end: CGFloat = 1053) -> CGFloat { ArrowCoverGeometry.bandStart(notchEnd: 824.5, menusEnd: menus, end: end) }
        XCTAssertEqual(start(400), 825)                    // menus courts : dès l'encoche
        XCTAssertEqual(start(980.4), 983)                  // ils la dépassent : après eux
        XCTAssertEqual(start(1050, end: 1085), 1052)
        XCTAssertEqual(start(1075, end: 1085), 1061)       // toujours la place des « … »
        XCTAssertEqual(start(nil), 1029)                   // inconnus : ne pas risquer de les effacer
    }
}
