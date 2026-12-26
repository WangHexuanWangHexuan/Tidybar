import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Le dessin d'une icône de la barre, détaché du fond d'écran qui est derrière elle.
public struct Glyph: Equatable {
    public let image: PixelGrid   // rogné au dessin, transparent autour ; couleurs prémultipliées
    /// Dessin d'une seule couleur, comme presque toutes les icônes : macOS peut alors le recolorer, clair ou sombre.
    public let isTemplate: Bool

    /// - bar : la barre avec l'icône. wallpaper : le fond d'écran seul, au même endroit.
    /// - Nil si rien n'est dessiné, ou si les deux images ne correspondent pas.
    ///
    /// Pour chaque point, la plus faible opacité qui explique la différence avec le fond : exacte pour une icône blanche
    /// ou noire, vraisemblable pour les autres.
    public static func extract(bar: PixelGrid, wallpaper: PixelGrid, threshold: Int = 14) -> Glyph? {
        guard bar.width == wallpaper.width, bar.height == wallpaper.height else { return nil }
        let w = bar.width, h = bar.height, tint = ArrowEraser.tint(of: bar, over: wallpaper)
        var alpha = [Double](repeating: 0, count: w * h), color = [Double](repeating: 0, count: w * h * 3)
        var box: (x0: Int, y0: Int, x1: Int, y1: Int)?, drawn = 0
        for i in 0..<(w * h) {
            var opacity = 0.0, contrast = 0
            for c in 0..<3 {
                let front = Double(bar.bytes[i * 4 + c]), back = Double(min(255, max(0, Int(wallpaper.bytes[i * 4 + c]) + tint[c])))
                contrast = max(contrast, Int(abs(front - back)))
                if front > back { opacity = max(opacity, (front - back) / (255 - back)) } else if front < back { opacity = max(opacity, (back - front) / back) }
            }
            guard contrast > threshold, opacity > 0 else { continue }
            alpha[i] = min(1, opacity)
            for c in 0..<3 {
                let front = Double(bar.bytes[i * 4 + c]), back = Double(min(255, max(0, Int(wallpaper.bytes[i * 4 + c]) + tint[c])))
                color[i * 3 + c] = min(255, max(0, (front - (1 - alpha[i]) * back) / alpha[i]))
            }
            drawn += 1
            let x = i % w, y = i / w
            box = box.map { (min($0.x0, x), min($0.y0, y), max($0.x1, x), max($0.y1, y)) } ?? (x, y, x, y)
        }
        guard let box, drawn * 4 <= w * h * 3 else { return nil }   // presque tout diffère : un autre fond d'écran

        let isTemplate = isSingleColor(alpha, color)
        let width = box.x1 - box.x0 + 1, height = box.y1 - box.y0 + 1
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let from = (y + box.y0) * w + x + box.x0, to = (y * width + x) * 4
                for c in 0..<3 { out[to + c] = isTemplate ? 0 : UInt8((color[from * 3 + c] * alpha[from]).rounded()) }
                out[to + 3] = UInt8((alpha[from] * 255).rounded())
            }
        }
        return PixelGrid(width: width, height: height, bytes: out).map { Glyph(image: $0, isTemplate: isTemplate) }
    }

    /// Quand la barre est opaque (réglage « Réduire la transparence », plein écran), le fond d'écran ne dit rien de ce qui est
    /// derrière l'icône : c'est la couleur la plus fréquente. Nil si la barre n'est pas unie.
    public static func extract(fromPlainBar bar: PixelGrid) -> Glyph? {
        var count: [Int: Int] = [:]
        for i in stride(from: 0, to: bar.bytes.count, by: 4) {
            count[Int(bar.bytes[i]) << 16 | Int(bar.bytes[i + 1]) << 8 | Int(bar.bytes[i + 2]), default: 0] += 1
        }
        guard let (color, times) = count.max(by: { $0.value < $1.value }), times * 3 > bar.width * bar.height else { return nil }
        let pixel = [UInt8(color >> 16 & 255), UInt8(color >> 8 & 255), UInt8(color & 255), 255]
        let plain = PixelGrid(width: bar.width, height: bar.height, bytes: (0..<(bar.width * bar.height)).flatMap { _ in pixel })
        return plain.flatMap { extract(bar: bar, wallpaper: $0) }
    }

    /// Vrai si rien ne se voit là : partout la même couleur, à peu de chose près.
    public static func isBlank(_ bar: PixelGrid) -> Bool {
        var least = [UInt8](repeating: 255, count: 3), most = [UInt8](repeating: 0, count: 3)
        for i in stride(from: 0, to: bar.bytes.count, by: 4) {
            for c in 0..<3 { (least[c], most[c]) = (min(least[c], bar.bytes[i + c]), max(most[c], bar.bytes[i + c])) }
        }
        return (0..<3).allSatisfy { Int(most[$0]) - Int(least[$0]) <= 14 }
    }

    /// Vrai si plus d'un centième du dessin a nettement changé, comme une tasse qui se vide.
    public func differs(from other: Glyph) -> Bool {
        let a = image, b = other.image
        guard isTemplate == other.isTemplate, abs(a.width - b.width) <= 1, abs(a.height - b.height) <= 1 else { return true }
        var changed = 0
        for y in 0..<min(a.height, b.height) {
            for x in 0..<min(a.width, b.width) {
                let i = (y * a.width + x) * 4, j = (y * b.width + x) * 4
                if (0..<4).contains(where: { abs(Int(a.bytes[i + $0]) - Int(b.bytes[j + $0])) > 90 }) { changed += 1 }
            }
        }
        return changed * 100 > a.width * a.height
    }

    /// Vrai si l'icône a vraiment changé d'état. Plus sûr que `differs`, qui prend une icône à peine déplacée pour une autre : dit si un clic a compté.
    public func hasFlipped(from other: Glyph) -> Bool { change(from: other) > 0.3 }

    /// Part du dessin qui a changé, de 0 (le même) à 1. Un glissement d'un point ou deux ne compte pas : une icône qui vient d'arriver finit de se
    /// placer, et ses bords ne tombent pas encore sur les mêmes points.
    func change(from other: Glyph) -> Double {
        guard isTemplate == other.isTemplate, abs(image.width - other.image.width) <= 2, abs(image.height - other.image.height) <= 2 else { return 1 }
        let a = softened(), b = other.softened(), width = max(a.width, b.width), height = max(a.height, b.height)
        func at(_ s: (width: Int, height: Int, values: [Int]), _ x: Int, _ y: Int, _ c: Int) -> Int {
            (0..<s.width).contains(x) && (0..<s.height).contains(y) ? s.values[(y * s.width + x) * 4 + c] : 0
        }
        func ink(_ values: [Int]) -> Int { stride(from: 3, to: values.count, by: 4).reduce(0) { $0 + values[$1] } }
        let channels = isTemplate ? 3...3 : 0...3   // une seule couleur : l'opacité dit tout
        var least = Int.max
        for dy in -2...2 {
            for dx in -2...2 {
                var sum = 0
                for y in -2..<(height + 2) {
                    for x in -2..<(width + 2) {
                        var most = 0
                        for c in channels { most = max(most, abs(at(a, x, y, c) - at(b, x + dx, y + dy, c))) }
                        sum += most
                    }
                    if sum >= least { break }
                }
                least = min(least, sum)
            }
        }
        return min(1, Double(least) / Double(max(1, ink(a.values), ink(b.values))))
    }

    /// Chaque point mélangé à ses voisins, avec une bordure de plus autour : ce qui reste quand les bords d'un trait bougent d'un demi-point.
    private func softened() -> (width: Int, height: Int, values: [Int]) {
        let w = image.width + 2, h = image.height + 2
        var values = [Int](repeating: 0, count: w * h * 4)
        for y in 0..<image.height {
            for x in 0..<image.width {
                for c in 0..<4 {
                    let value = Int(image.bytes[(y * image.width + x) * 4 + c])
                    guard value > 0 else { continue }
                    for ny in y...(y + 2) { for nx in x...(x + 2) { values[(ny * w + nx) * 4 + c] += value } }
                }
            }
        }
        return (w, h, values)
    }

    /// Le premier dessin, si l'icône est suivie d'un texte : le nuage de « ☁ 4 °C ». Nil si rien ne ressemble à un dessin seul.
    /// - gap : nombre de colonnes vides qui séparent un dessin de son texte.
    public func leadingIcon(maxWidth: Int, gap: Int) -> Glyph? {
        func isEmpty(_ x: Int) -> Bool { (0..<image.height).allSatisfy { image.bytes[($0 * image.width + x) * 4 + 3] < 24 } }
        var end = 0, empty = 0   // fin du premier dessin
        for x in 0..<image.width {
            empty = isEmpty(x) ? empty + 1 : 0
            if empty == gap { end = x - gap + 1; break }
        }
        guard end > 0, end <= maxWidth else { return nil }
        let rows = (0..<image.height).filter { y in (0..<end).contains { image.bytes[(y * image.width + $0) * 4 + 3] >= 24 } }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        let height = bottom - top + 1
        // Un mot est bien plus large que haut, un chiffre ou une lettre bien plus haut que large.
        guard end * 10 <= height * 17, end * 10 >= height * 8 else { return nil }
        var out: [UInt8] = []
        for y in top...bottom { out += image.bytes[(y * image.width) * 4..<(y * image.width + end) * 4] }
        return PixelGrid(width: end, height: height, bytes: out).map { Glyph(image: $0, isTemplate: isTemplate) }
    }

    /// Vrai si le cœur des traits a une seule couleur, sans teinte. Leurs bords, adoucis, ne comptent pas.
    private static func isSingleColor(_ alpha: [Double], _ color: [Double]) -> Bool {
        var count = [Int](repeating: 0, count: 256), total = 0, tinted = 0
        for i in alpha.indices where alpha[i] > 0.6 {
            let parts = [color[i * 3], color[i * 3 + 1], color[i * 3 + 2]]
            if parts.max()! - parts.min()! > 60 { tinted += 1 }
            count[Int(parts.reduce(0, +) / 3)] += 1
            total += 1
        }
        guard total > 0 else { return true }   // traits très légers : rien ne dit qu'il y a des couleurs
        var middle = 0, seen = 0
        while middle < 255, seen + count[middle] < total / 2 { seen += count[middle]; middle += 1 }
        let near = count[max(0, middle - 60)...min(255, middle + 60)].reduce(0, +)
        return tinted * 20 <= total && near * 100 >= total * 93
    }
}
