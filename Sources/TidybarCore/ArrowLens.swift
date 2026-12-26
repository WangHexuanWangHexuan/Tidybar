import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Mode d'emploi du cache vivant : pour chaque pixel, où macOS doit aller chercher la couleur, à côté des traits de la flèche ou
/// dans un trait. Rien n'est copié : si le fond change ou si la barre s'efface, le cache change avec elle, à la même image.
///
/// Une carte est une image : le rouge dit de combien aller à droite, le vert de combien monter, le bleu quelle part du
/// pixel remplacer (0 : rien, 255 : tout).
public struct ArrowLens: Equatable {
    /// Écarts maximaux, en points, que les cartes peuvent coder.
    public static let sideReach: CGFloat = 16, inkReach: CGFloat = 24
    /// À poser en premier : les trois points, de la couleur du trait. Écarts dans les deux sens, 0 étant au milieu de l'échelle.
    /// Nil si le cache doit seulement effacer la flèche.
    public let ink: PixelGrid?
    /// À poser ensuite, l'une sur l'autre. À la place de chaque trait, le fond qui se trouve juste à sa gauche, puis, de plus en plus en
    /// allant vers elle, celui de droite. Toujours à la même hauteur : au début et à la fin de Mission Control, un bord
    /// horizontal traverse la barre.
    public let left: PixelGrid, right: PixelGrid
    /// Milieu des « … », en points depuis le coin en haut à gauche.
    public let center: CGPoint
    /// Largeur d'un point, en pixels.
    public let scale: CGFloat
    /// Couleur du trait dans la photo : rouge, vert, bleu. Et vrai s'il est plus clair que le fond.
    public let color: [UInt8], isLight: Bool
    private let box: [Int]   // bords de la flèche, en pixels

    /// Ce qu'on voit de la flèche dans une photo de la barre, en pixels.
    struct Sight {
        let left, right, top, bottom: Int   // dernier pixel compris
        let mirror: Int                     // x devient `mirror` − x quand la flèche se retourne
        let core: (x: Int, y: Int)          // en plein trait, que la flèche soit repliée ou dépliée
        let strength: Int                   // contraste du trait avec le fond
        let strokes: [Int]
    }

    /// `bar` : photo de la barre à l'endroit de la flèche, sans les fenêtres de Tidybar. `axis` : milieu du cadre que macOS donne
    /// à la flèche, en points. Dépliée, elle se retourne autour de lui, et non de son propre dessin, décalé d'un demi-point.
    /// `dots` : montrer les « … » à la place de la flèche. Nil si la flèche ne se voit pas nettement, ou n'est pas à sa place : elle y glisse encore quand une icône vient d'arriver.
    public init?(bar: PixelGrid, scale: CGFloat, axis: CGFloat, dots: Bool = true) {
        guard scale > 0, let sight = Self.arrow(in: bar, scale: scale, axis: axis),
              abs(CGFloat(sight.left + sight.right - sight.mirror)) <= 4 * scale else { return nil }
        let w = bar.width, h = bar.height, contrast = Self.contrast(in: bar, scale: scale)

        // Les traits, avec leurs bords adoucis, un pixel de plus par sécurité, et leur reflet : dépliée, la flèche se retourne.
        var covered = [Bool](repeating: false, count: w * h)
        for y in max(0, sight.top - 1)...min(h - 1, sight.bottom + 1) {
            for x in max(0, sight.left - 1)...min(w - 1, sight.right + 1) where contrast[y * w + x] * 8 >= sight.strength {
                for column in [x, sight.mirror - x] {
                    for dy in -1...1 { for dx in -1...1 where (1..<w - 1).contains(column + dx) && (0..<h).contains(y + dy) {
                        covered[(y + dy) * w + column + dx] = true
                    } }
                }
            }
        }

        let center = CGPoint(x: axis, y: CGFloat(sight.top + sight.bottom + 1) / 2 / scale)
        let circles = dots ? Dots.circles(around: center) : []
        // Part de chaque pixel prise par les points, avec leurs bords adoucis.
        let dotted: [CGFloat] = (0..<w * h).map { i in
            circles.map { c in
                let away = hypot((CGFloat(i % w) + 0.5) / scale - c.midX, (CGFloat(i / w) + 0.5) / scale - c.midY)
                return min(1, max(0, (c.width / 2 - away) * scale + 0.5))
            }.max() ?? 0
        }
        var ink = [UInt8](), left = [UInt8](), right = [UInt8]()
        func code(_ part: CGFloat) -> UInt8 { UInt8(min(255, max(0, (part * 255).rounded()))) }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, dot = dotted[i]
            ink += [code(CGFloat(sight.core.x - x) / scale / Self.inkReach + 0.5), code(CGFloat(y - sight.core.y) / scale / Self.inkReach + 0.5), code(dot), 255]
            // Au bord d'un point, n'enlever que ce que le trait y ajoute.
            let stroke = min(1, CGFloat(contrast[i]) / CGFloat(sight.strength))
            let part = dot == 0 ? (covered[i] ? 1 : 0) : (1 - dot) * stroke / (dot + (1 - dot) * stroke)
            var a = x, b = x   // les pixels de fond les plus proches ; les colonnes du bord en sont toujours
            while a > 0, covered[y * w + a] || dotted[y * w + a] > 0 { a -= 1 }
            while b < w - 1, covered[y * w + b] || dotted[y * w + b] > 0 { b += 1 }
            let toRight = b > a ? part * CGFloat(x - a) / CGFloat(b - a) : 0
            left += [code(CGFloat(x - a) / scale / Self.sideReach), 0, code(toRight < 1 ? (part - toRight) / (1 - toRight) : 0), 255]
            right += [code(CGFloat(b - x) / scale / Self.sideReach), 0, code(toRight), 255]
        } }
        guard let left = PixelGrid(width: w, height: h, bytes: left), let right = PixelGrid(width: w, height: h, bytes: right) else { return nil }
        self.ink = dots ? PixelGrid(width: w, height: h, bytes: ink) : nil
        self.left = left
        self.right = right
        self.center = center
        self.scale = scale
        box = [sight.left, sight.right, sight.top, sight.bottom]
        func rgb(_ x: Int) -> [UInt8] { Array(bar.bytes[(sight.core.y * w + x) * 4..<(sight.core.y * w + x) * 4 + 3]) }
        color = rgb(sight.core.x)
        isLight = color.reduce(0) { $0 + Int($1) } > rgb(0).reduce(0) { $0 + Int($1) }   // la colonne du bord est du fond
    }

    /// La flèche est-elle au même endroit dans les deux photos ? Sinon elle glisse encore, et les points viseraient à côté du trait.
    public func isStill(since earlier: ArrowLens) -> Bool {
        zip(box, earlier.box).allSatisfy { abs($0 - $1) <= 1 }
    }

    /// Ce que le cache montre vraiment. Contrastes avec le fond, sur 255.
    public struct Result: Equatable, CustomStringConvertible {
        public let arrow: Int     // trait de la flèche, sans le cache
        public let remains: Int   // ce qu'il en reste avec
        public let dots: [Int]
        /// La flèche a disparu, et les points se voient.
        public var isRight: Bool { remains * 4 <= arrow && dots.allSatisfy { $0 * 2 >= arrow } }
        public var description: String { "flèche \(arrow), reste \(remains), points \(dots)" }
    }

    /// Le cache fait-il ce qu'on attend de lui ? `bar` : la barre sans Tidybar. `seen` : la même, telle que l'utilisateur la voit.
    /// Nil si la flèche ne se voit pas dans `bar` : la barre est peut-être cachée, on ne peut rien conclure.
    public func result(bar: PixelGrid, seen: PixelGrid) -> Result? {
        guard bar.width == seen.width, bar.height == seen.height, let sight = Self.arrow(in: bar, scale: scale, axis: center.x) else { return nil }
        let now = Self.contrast(in: seen, scale: scale), w = seen.width
        let centers = Dots.circles(around: center).map { CGPoint(x: $0.midX * scale, y: $0.midY * scale) }
        let rest = sight.strokes.filter { i in
            centers.allSatisfy { hypot(CGFloat(i % w) + 0.5 - $0.x, CGFloat(i / w) + 0.5 - $0.y) > 2.4 * scale }
        }
        guard rest.isEmpty == false else { return nil }
        let shown = centers.map { p -> Int in
            let i = Int(p.y) * w + Int(p.x)
            return now.indices.contains(i) ? now[i] : 0
        }
        return Result(arrow: sight.strength, remains: rest.reduce(0) { $0 + now[$1] } / rest.count, dots: ink == nil ? [] : shown)
    }

    /// Repère la flèche : ce qui tranche avec le fond, au milieu de la photo. Nil si on n'y trouve rien qui ait sa taille.
    static func arrow(in bar: PixelGrid, scale: CGFloat, axis: CGFloat) -> Sight? {
        let w = bar.width, h = bar.height, contrast = contrast(in: bar, scale: scale)
        guard let strongest = contrast.max(), strongest > 40 else { return nil }
        let strokes = contrast.indices.filter { contrast[$0] * 2 >= strongest }
        let xs = strokes.map { $0 % w }, ys = strokes.map { $0 / w }
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
        let width = CGFloat(right + 1 - left) / scale, height = CGFloat(bottom + 1 - top) / scale
        guard (5...18).contains(width), (5...17).contains(height), strokes.count * 4 <= (right + 1 - left) * (bottom + 1 - top) * 3 else { return nil }
        // Le pixel le mieux entouré de trait, et dont le reflet l'est aussi : dépliée, la flèche se retourne (« ou »).
        func depth(_ x: Int, _ y: Int) -> Int {
            var total = 0
            for dy in -1...1 { for dx in -1...1 where (0..<w).contains(x + dx) && (0..<h).contains(y + dy) {
                total += min(contrast[(y + dy) * w + x + dx], strongest * 9 / 10)   // l'encre n'est pas partout aussi vive
            } }
            return total
        }
        let mirror = Int((axis * scale * 2).rounded()) - 1
        var core = (x: 0, y: 0), best = (both: -1, own: -1)
        for i in strokes {
            let x = i % w, y = i / w, own = depth(x, y), score = (both: min(own, depth(mirror - x, y)), own: own)
            if score > best { (core, best) = ((x, y), score) }
        }
        return Sight(left: left, right: right, top: top, bottom: bottom, mirror: mirror, core: core, strength: strongest, strokes: strokes)
    }

    /// Écart de chaque pixel avec le fond qu'on attend là, d'après ce qu'il y a au-dessus et au-dessous de la flèche.
    static func contrast(in bar: PixelGrid, scale: CGFloat) -> [Int] {
        let w = bar.width, h = bar.height
        var out = [Int](repeating: 0, count: w * h)
        let first = max(2, h / 2 - Int(9 * scale)), last = min(h - 3, h / 2 + Int(9 * scale))   // la flèche tient entre ces lignes
        guard first < last else { return out }
        for x in 0..<w { for c in 0..<3 {
            func edge(_ a: Int, _ b: Int) -> Int { Int(bar.bytes[(a * w + x) * 4 + c]) + Int(bar.bytes[(b * w + x) * 4 + c]) }
            let from = edge(first - 1, first - 2), to = edge(last + 1, last + 2)
            for y in first...last {
                let expected = (from * (last - y) + to * (y - first)) / (last - first) / 2
                out[y * w + x] = max(out[y * w + x], abs(Int(bar.bytes[(y * w + x) * 4 + c]) - expected))
            }
        } }
        return out
    }
}
