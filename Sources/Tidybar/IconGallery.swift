#if os(macOS)
import AppKit
import TidybarCore

/// Les vrais dessins des icônes qui disent si leur app est allumée, comme la tasse de Caffeine, pour les montrer dans la liste à la
/// place de l'icône de l'app. Photographiés derrière le rideau quand les icônes sont sorties, et gardés en mémoire seulement.
final class IconGallery {
    private var pictures: [String: NSImage] = [:]
    private var glyphs: [String: Glyph] = [:]
    private var others: [String: (glyph: Glyph, picture: NSImage)] = [:]   // l'autre dessin d'une app qui s'allume et s'éteint
    private var takenAt: [String: Date] = [:]   // dernière photo de chaque icône, même si on n'a rien pu en tirer
    /// Appelé quand un dessin change.
    var onChange: () -> Void = {}
    /// Taille commune, pour que les noms restent alignés dans la liste.
    static let canvas = NSSize(width: 22, height: 18)

    func picture(for key: String) -> NSImage? { pictures[key] }
    /// Le dessin que la liste montre.
    func glyph(for key: String) -> Glyph? { glyphs[key] }

    /// Vrai si cette icône n'a pas été photographiée depuis ce nombre de secondes.
    func isStale(_ key: String, after seconds: Double) -> Bool { takenAt[key].map { Date().timeIntervalSince($0) > seconds } ?? true }

    /// Introuvable dans la barre cette fois : ne pas la chercher de nouveau à chaque ouverture de la liste.
    func skip(_ key: String) { takenAt[key] = Date() }

    /// L'icône a pu changer : la photographier dès que possible. Son dernier dessin reste en attendant.
    func expire(_ key: String? = nil) {
        if let key { takenAt[key] = nil } else { takenAt = [:] }
    }

    /// L'app vient de basculer sans qu'on puisse la photographier : montrer son autre dessin, ou l'icône de l'app s'il est inconnu. L'ancien dessin
    /// dirait le contraire de la vérité.
    func turnOver(_ key: String) {
        let now = glyphs[key].flatMap { glyph in pictures[key].map { (glyph, $0) } }
        (glyphs[key], pictures[key]) = (others[key]?.glyph, others[key]?.picture)
        others[key] = now
        onChange()
    }

    /// Ce qu'une photo a donné : le dessin de chaque icône, celles dont il n'est plus celui de la liste, et celles dont la place est vide.
    struct Shot { var seen: [String: Glyph] = [:], changed = Set<String>(), blank = Set<String>() }

    /// Photographie ces icônes, dont on donne la place dans la barre, et met à jour celles de la liste. `isStill` : faux si la barre a bougé
    /// entre-temps, et que l'image ne montre donc plus ce qu'on croit.
    @MainActor
    @discardableResult
    func shoot(_ icons: [(key: String, frame: CGRect)], in strip: CGRect, isStill: () -> Bool) async -> Shot {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), icons.isEmpty == false else { return Shot() }
        async let first = BarCamera.capture(strip, .bar)
        async let second = BarCamera.capture(strip, .wallpaper)
        guard let bar = await first, let wallpaper = await second, isStill() else { return Shot() }
        let scale = CGFloat(bar.width) / strip.width, margin = (3 * scale).rounded()   // bords de la barre : l'ombre d'une fenêtre peut y tomber
        var shot = Shot()
        for icon in icons {
            let zone = CGRect(x: (icon.frame.minX - strip.minX) * scale, y: margin, width: icon.frame.width * scale, height: CGFloat(bar.height) - 2 * margin).integral
            takenAt[icon.key] = Date()
            guard let (glyph, picture) = Self.picture(of: bar.cropping(to: zone), over: wallpaper.cropping(to: zone), scale: scale) else {
                if Self.isBlank(bar.cropping(to: zone)) { shot.blank.insert(icon.key) }
                continue
            }
            shot.seen[icon.key] = glyph
            guard glyphs[icon.key].map({ glyph.differs(from: $0) }) ?? true else { continue }
            if let old = glyphs[icon.key], let oldPicture = pictures[icon.key], glyph.hasFlipped(from: old) { others[icon.key] = (old, oldPicture) }
            glyphs[icon.key] = glyph
            pictures[icon.key] = picture
            shot.changed.insert(icon.key)
        }
        if shot.changed.isEmpty == false { onChange() }
        return shot
    }

    /// Nil si rien n'est dessiné là, ou si c'est trop large pour une liste, comme un texte : l'icône de l'app convient alors
    /// mieux. D'un dessin suivi d'un texte, ne garde que le dessin.
    private static func picture(of bar: CGImage?, over wallpaper: CGImage?, scale: CGFloat) -> (Glyph, NSImage)? {
        guard let bar, let wallpaper, let space = wallpaper.colorSpace, space.model == .rgb,
              let front = BarCamera.pixels(of: bar, in: space), let back = BarCamera.pixels(of: wallpaper, in: space),
              let whole = Glyph.extract(bar: front, wallpaper: back) ?? Glyph.extract(fromPlainBar: front) else { return nil }
        let widest = Int((canvas.width + 6) * scale)
        guard let glyph = whole.image.width <= widest ? whole : whole.leadingIcon(maxWidth: widest, gap: Int(3 * scale)),
              let image = BarCamera.image(from: glyph.image, in: space) else { return nil }
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard size.width >= 4, size.height >= 4 else { return nil }
        let picture = centered(NSImage(cgImage: image, size: size), size)
        picture.isTemplate = glyph.isTemplate   // macOS lui donne alors la couleur du texte de la liste
        return (glyph, picture)
    }

    private static func isBlank(_ bar: CGImage?) -> Bool {
        bar.flatMap { BarCamera.pixels(of: $0, in: CGColorSpaceCreateDeviceRGB()) }.map { Glyph.isBlank($0) } ?? false
    }

    /// Dessin au centre de la taille commune, rétréci s'il le faut.
    static func centered(_ image: NSImage, _ size: NSSize) -> NSImage {
        let shrink = min(1, canvas.width / size.width, canvas.height / size.height)
        return NSImage(size: canvas, flipped: false) { bounds in
            let w = size.width * shrink, h = size.height * shrink
            image.draw(in: NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
            return true
        }
    }
}
#endif
