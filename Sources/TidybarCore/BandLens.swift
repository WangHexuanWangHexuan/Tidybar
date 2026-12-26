import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Mode d'emploi du cache large : il efface tout ce que la barre montre, sur toute sa largeur. Chaque pixel y devient un mélange du fond tout en
/// haut et tout en bas de la barre, à la même colonne. Aucune icône ne va jusque-là, ni les pastilles, qui sont les plus hautes. Pas de photo à prendre.
///
/// Deux cartes, comme celles d'`ArrowLens`, à poser l'une sur l'autre. Elles sont les mêmes pour toutes les colonnes, sauf les bords, fondus : seule celle
/// du milieu est à étirer (`center`).
public struct BandLens: Equatable {
    /// Où prendre le fond, en points depuis le haut et depuis le bas. Les pastilles s'arrêtent à 4,5 points. En bas, le verre d'une liste ou d'un panneau
    /// ouvert déborde de 2,5 points sur la barre, et y montre la fenêtre de derrière : pris plus bas, ce blanc remonterait en un trait à travers les « … ».
    /// En haut, la première image de Mission Control n'a changé que 1 ou 2 points : pris plus haut, elle ferait déjà un rectangle.
    /// Et un peu plus loin, où commence ce qui est remplacé : la seconde carte ne doit pas lire ce que la première vient de changer.
    static let edge: CGFloat = 3.75, margin: CGFloat = 4
    /// Largeur de chaque bord fondu, en points. Le mélange n'a pas tout à fait la couleur du fond d'à côté : un bord net se devinerait.
    public static let soft: CGFloat = 2
    /// D'abord, à la place de chaque pixel, le fond du haut. Ensuite, de plus en plus en descendant, celui du bas.
    public let top: PixelGrid, bottom: PixelGrid
    /// Écart maximal, en points, que les cartes codent : vers le haut pour la première, vers le bas pour la seconde.
    public let reach: CGFloat
    public let scale: CGFloat
    /// La colonne à étirer, en part de la largeur des cartes.
    public let center: CGRect

    /// `height` : hauteur de la barre, en points. `scale` : pixels par point.
    public init?(height: CGFloat, scale: CGFloat) {
        let rows = Int((height * scale).rounded()), first = Self.edge, last = height - Self.edge
        guard scale > 0, last - first > 10 else { return nil }
        reach = last - first
        func code(_ part: CGFloat) -> UInt8 { UInt8(min(255, max(0, (part * 255).rounded()))) }
        let side = Int((Self.soft * scale).rounded()), columns = side * 2 + 3   // étirée, une colonne se mélange à ses voisines : elles sont pareilles
        var top = [UInt8](), bottom = [UInt8]()
        for row in 0..<rows {
            let y = (CGFloat(row) + 0.5) / scale, part = (y - first) / reach   // 0 en haut, 1 en bas
            let isInside = y > Self.margin && y < height - Self.margin
            for column in 0..<columns {
                let share = isInside ? min(1, (CGFloat(min(column, columns - 1 - column)) + 0.5) / CGFloat(side)) : 0
                // Les deux passages ensemble gardent (1 - share) de la barre : le premier doit tenir compte de ce que le second prendra.
                top += [0, code(part), code(isInside ? share * (1 - part) / (1 - share * part) : 0), 255]
                bottom += [0, code(1 - part), code(share * part), 255]
            }
        }
        guard let first = PixelGrid(width: columns, height: rows, bytes: top),
              let second = PixelGrid(width: columns, height: rows, bytes: bottom) else { return nil }
        self.top = first
        self.bottom = second
        self.scale = scale
        center = CGRect(x: CGFloat(side + 1) / CGFloat(columns), y: 0, width: 1 / CGFloat(columns), height: 1)
    }

    /// Ce qui dépasse encore du fond dans une photo du cache, sur 255 : le pire pixel. Une icône laisserait plus de 40.
    public static func remains(in seen: PixelGrid, scale: CGFloat) -> Int { ArrowLens.contrast(in: seen, scale: scale).max() ?? 0 }

    /// Vrai si les icônes de cette photo de la barre sont claires, faux si elles sont foncées : les « … » doivent être pareils. Nil si trop peu se voient.
    public static func hasLightIcons(_ bar: PixelGrid, scale: CGFloat) -> Bool? {
        let w = bar.width, last = bar.height - 1, contrast = ArrowLens.contrast(in: bar, scale: scale)
        func light(_ i: Int) -> Int { Int(bar.bytes[i * 4]) + Int(bar.bytes[i * 4 + 1]) + Int(bar.bytes[i * 4 + 2]) }
        var lighter = 0, darker = 0
        for (i, strength) in contrast.enumerated() where strength > 40 {
            if light(i) * 2 > light(i % w) + light(last * w + i % w) { lighter += 1 } else { darker += 1 }   // le fond, tout en haut et tout en bas
        }
        return CGFloat(lighter + darker) > 40 * scale * scale ? lighter > darker : nil
    }
}

/// L'autre mode d'emploi du cache large, le temps que Mission Control s'ouvre ou se ferme. Un bord horizontal du fond d'écran traverse alors la barre :
/// mélanger le haut et le bas y ferait un rectangle. Chaque pixel prend plutôt la couleur du fond à sa hauteur, à gauche et à droite du cache, là où il
/// n'y a jamais d'icône : juste après les menus ou l'encoche, et sur notre propre icône, vide. Le détail du fond se perd, mais un instant seulement.
///
/// Deux cartes d'une seule rangée, à étirer en hauteur et à poser l'une sur l'autre : le fond de gauche partout, puis de plus en plus celui de droite.
public struct SideLens: Equatable {
    /// Où prendre le fond, en points depuis chaque bout du cache, et où commence ce qui est remplacé.
    static let edge: CGFloat = 3.25, margin: CGFloat = 4
    public let left: PixelGrid, right: PixelGrid
    /// Écart maximal, en points, que les cartes codent : vers la gauche pour la première, vers la droite pour la seconde.
    public let reach: CGFloat

    /// `width` : largeur du cache, en points. `scale` : pixels par point.
    public init?(width: CGFloat, scale: CGFloat) {
        let columns = Int((width * scale).rounded())
        reach = width - 2 * Self.edge
        guard scale > 0, reach > 10 else { return nil }
        func code(_ part: CGFloat) -> UInt8 { UInt8(min(255, max(0, (part * 255).rounded()))) }
        var left = [UInt8](), right = [UInt8]()
        for column in 0..<columns {
            let x = (CGFloat(column) + 0.5) / scale, part = (x - Self.edge) / reach, isInside = x > Self.margin && x < width - Self.margin
            left += [code(part), 0, isInside ? 255 : 0, 255]
            right += [code(1 - part), 0, isInside ? code(part) : 0, 255]
        }
        guard let first = PixelGrid(width: columns, height: 1, bytes: left), let second = PixelGrid(width: columns, height: 1, bytes: right) else { return nil }
        self.left = first
        self.right = second
    }
}
