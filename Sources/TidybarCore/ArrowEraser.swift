import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Image en RVBA, 8 bits par composante.
public struct PixelGrid: Equatable {
    public let width: Int
    public let height: Int
    public var bytes: [UInt8]
    public init?(width: Int, height: Int, bytes: [UInt8]) {
        guard width > 0, height > 0, bytes.count == width * height * 4 else { return nil }
        self.width = width; self.height = height; self.bytes = bytes
    }
    /// Ces colonnes seulement. Nil s'il n'en reste aucune.
    public func columns(_ range: Range<Int>) -> PixelGrid? {
        let range = range.clamped(to: 0..<width)
        return PixelGrid(width: range.count, height: height, bytes: (0..<height).flatMap { bytes[($0 * width + range.lowerBound) * 4..<($0 * width + range.upperBound) * 4] })
    }
}

/// Efface le dessin de la flèche, et lui seul : là où il n'y a pas de trait, l'image est transparente.
/// Si les couleurs de la barre changent (Mission Control, autre fond d'écran), aucun rectangle n'apparaît.
public enum ArrowEraser {
    /// - bar : la barre avec la flèche. wallpaper : le fond d'écran seul, au même endroit.
    /// - Renvoie nil si presque tout diffère : les deux images ne correspondent pas.
    public static func patch(bar: PixelGrid, wallpaper: PixelGrid, threshold: Int = 12, radius: Int = 3) -> PixelGrid? {
        guard bar.width == wallpaper.width, bar.height == wallpaper.height else { return nil }
        let w = bar.width, h = bar.height, count = w * h
        let tint = tint(of: bar, over: wallpaper)

        var strokes: [Int] = []
        for i in 0..<count {
            var differs = false
            for c in 0..<3 {
                let difference: Int = Int(bar.bytes[i * 4 + c]) - Int(wallpaper.bytes[i * 4 + c]) - tint[c]
                if abs(difference) > threshold { differs = true }
            }
            if differs { strokes.append(i) }
        }
        guard strokes.count * 2 <= count else { return nil }

        // On efface aussi le reflet du dessin : la flèche se retourne (« ou ») quand elle change d'état.
        let xs = strokes.map { $0 % w }
        let mirror = (xs.min() ?? 0) + (xs.max() ?? 0)
        var erase = [Bool](repeating: false, count: count)
        for i in strokes {
            let y = i / w
            for x in [i % w, mirror - i % w] {
                for dy in -radius...radius {
                    for dx in -radius...radius where (0..<w).contains(x + dx) && (0..<h).contains(y + dy) {
                        erase[(y + dy) * w + x + dx] = true
                    }
                }
            }
        }

        var out = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count where erase[i] {
            for c in 0..<3 { out[i * 4 + c] = UInt8(min(255, max(0, Int(wallpaper.bytes[i * 4 + c]) + tint[c]))) }
            out[i * 4 + 3] = 255
        }
        return PixelGrid(width: w, height: h, bytes: out)
    }

    /// Couleur du dessin de la flèche, pour tracer les « … » avec la même. Nil si aucun trait n'est visible.
    public static func ink(bar: PixelGrid, wallpaper: PixelGrid, threshold: Int = 40) -> (r: Int, g: Int, b: Int)? {
        guard bar.width == wallpaper.width, bar.height == wallpaper.height else { return nil }
        let count = bar.width * bar.height
        let tint = tint(of: bar, over: wallpaper)
        var contrast = [Int](repeating: 0, count: count)
        for i in 0..<count {
            for c in 0..<3 {
                let difference: Int = Int(bar.bytes[i * 4 + c]) - Int(wallpaper.bytes[i * 4 + c]) - tint[c]
                contrast[i] = max(contrast[i], abs(difference))
            }
        }
        guard let strongest = contrast.max(), strongest > threshold else { return nil }
        // Le cœur des traits : les bords, adoucis, sont mélangés au fond.
        let core = (0..<count).filter { contrast[$0] * 5 >= strongest * 4 }
        func mean(_ c: Int) -> Int {
            var total = 0
            for i in core { total += Int(bar.bytes[i * 4 + c]) }
            return total / core.count
        }
        return (mean(0), mean(1), mean(2))
    }

    /// La barre peut teinter légèrement le fond d'écran : décalage typique, par couleur.
    static func tint(of bar: PixelGrid, over wallpaper: PixelGrid) -> [Int] {
        var result: [Int] = []
        for c in 0..<3 {
            var differences: [Int] = []
            differences.reserveCapacity(bar.width * bar.height)
            for i in 0..<(bar.width * bar.height) {
                differences.append(Int(bar.bytes[i * 4 + c]) - Int(wallpaper.bytes[i * 4 + c]))
            }
            result.append(median(differences))
        }
        return result
    }

    static func median(_ values: [Int]) -> Int {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }
}

/// Les « … » dessinés à la place de la flèche. Mesures relevées sur la vraie barre :
/// même largeur (12 points) et même centre que la flèche.
public enum Dots {
    public static let diameter: CGFloat = 2.6
    public static let spacing: CGFloat = 4.75

    public static func circles(in bounds: CGRect) -> [CGRect] { circles(around: CGPoint(x: bounds.midX, y: bounds.midY)) }

    public static func circles(around center: CGPoint) -> [CGRect] {
        [-1, 0, 1].map { (k: CGFloat) in
            CGRect(x: center.x + k * spacing - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        }
    }
}
