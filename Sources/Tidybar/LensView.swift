#if os(macOS)
import AppKit
import TidybarCore

/// Du fond vivant : une couche où macOS redessine lui-même, à chaque image, ce qui se trouve derrière la fenêtre. C'est ce qui lui sert
/// pour ses effets de verre. Aucune capture : ni retard, ni point d'enregistrement.
///
/// Ces fonctions ne sont pas documentées. Si l'une manque, `isAvailable` est faux. Si elles changent, `ArrowCover` le voit et
/// revient au dessin figé.
enum Glass {
    static let isAvailable: Bool = {
        guard let layer = backdropClass?.init(), let filter = displacement() else { return false }
        let keys = filter.perform(NSSelectorFromString("inputKeys"))?.takeUnretainedValue() as? [String] ?? []
        return ["setWindowServerAware:", "setGroupName:", "setScale:"].allSatisfy { layer.responds(to: NSSelectorFromString($0)) }
            && ["inputAmount", "inputOffset", "inputSourceSublayerName"].allSatisfy(keys.contains)
    }()

    private static let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type

    private static func displacement() -> NSObject? {
        guard let kind = NSClassFromString("CAFilter") as? NSObject.Type, kind.responds(to: NSSelectorFromString("filterWithType:")),
              kind.responds(to: NSSelectorFromString("filterTypes")), kind.instancesRespond(to: NSSelectorFromString("inputKeys")),
              let types = kind.perform(NSSelectorFromString("filterTypes"))?.takeUnretainedValue() as? [String],
              types.contains("displacementMap") else { return nil }
        return kind.perform(NSSelectorFromString("filterWithType:"), with: "displacementMap")?.takeUnretainedValue() as? NSObject
    }

    /// Le fond tel quel. Chaque couche voit ce que celles du dessous ont déjà dessiné, à condition d'avoir son propre `group` : dans le
    /// même, elles partageraient une seule image du fond.
    static func plain(_ frame: CGRect, group: String) -> CALayer? {
        guard isAvailable, let layer = backdropClass?.init() else { return nil }
        layer.frame = frame
        layer.setValue(true, forKey: "windowServerAware")   // voir derrière la fenêtre, et pas seulement dedans
        layer.setValue(group, forKey: "groupName")
        layer.setValue(1, forKey: "scale")
        return layer
    }

    /// Le fond, où chaque pixel vient d'ailleurs, d'après une carte (voir `ArrowLens`). `middle` : valeur de la carte qui veut dire « ne
    /// pas bouger ». La carte est un tableau de nombres : elle doit avoir les couleurs de l'écran, pour que macOS ne les convertisse pas.
    static func bent(_ frame: CGRect, group: String, map: CGImage?, amount: CGFloat, middle: CGFloat = 0) -> CALayer? {
        guard let map, let layer = plain(frame, group: group), let filter = displacement() else { return nil }
        let source = CALayer()
        source.name = "carte"
        source.frame = CGRect(origin: .zero, size: frame.size)
        source.contents = map
        layer.addSublayer(source)
        filter.setValue(amount, forKey: "inputAmount")
        filter.setValue(NSValue(point: NSPoint(x: middle, y: middle)), forKey: "inputOffset")
        filter.setValue("carte", forKey: "inputSourceSublayerName")
        layer.filters = [filter]
        return layer
    }

    /// Deux couches qui remplacent tout un morceau de la barre par les couleurs de son haut et de son bas (voir `BandLens`).
    static func bands(_ lens: BandLens, _ frame: CGRect, group: String, in space: CGColorSpace) -> [CALayer] {
        [(lens.top, lens.reach, "haut"), (lens.bottom, -lens.reach, "bas")].compactMap { map, amount, name in
            guard let layer = bent(frame, group: group + "." + name, map: BarCamera.image(from: map, in: space), amount: amount),
                  let source = layer.sublayers?.first else { return nil }
            source.contentsScale = lens.scale
            source.contentsCenter = lens.center   // étirer le milieu, pas les bords fondus
            return layer
        }
    }

    static func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Le cache vivant : la flèche disparaît sous le fond voisin, et trois points prennent la couleur de son trait. Tout suit la barre, à la
/// même image.
final class LensView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // le clic est pour la vue du dessous

    /// `space` : couleurs de l'écran.
    func show(_ lens: ArrowLens, in space: CGColorSpace) {
        let frame = CGRect(x: 0, y: 0, width: CGFloat(lens.left.width) / lens.scale, height: CGFloat(lens.left.height) / lens.scale)
        func image(_ map: PixelGrid?) -> CGImage? { map.flatMap { BarCamera.image(from: $0, in: space) } }
        // Les points passent les premiers, tant que la flèche est là.
        let layers = [
            Glass.bent(frame, group: "tidybar.points", map: image(lens.ink), amount: ArrowLens.inkReach, middle: 0.5),
            Glass.bent(frame, group: "tidybar.gauche", map: image(lens.left), amount: -ArrowLens.sideReach),
            Glass.bent(frame, group: "tidybar.droite", map: image(lens.right), amount: ArrowLens.sideReach),
        ].compactMap { $0 }
        Glass.withoutAnimation { layer?.sublayers = layers }
    }

    func clear() { Glass.withoutAnimation { layer?.sublayers = nil } }
}

/// Cache la flèche pendant qu'elle glisse : une icône vient d'arriver à sa droite, ou d'en partir. Un verre glisse avec elle. Il efface tout trait
/// fin, car on ne sait où elle est qu'à quelques points près : il garde partout le plus sombre du fond et de ce même fond pris un peu plus loin, à
/// gauche et à droite (le plus clair, si la flèche est foncée). Les points sont par-dessus.
final class SlideCover {
    /// Au bout de ce temps, la flèche est presque arrivée : à un cinquième de point.
    static let duration = 0.35
    /// Et là, tout à fait. Avant, le cache habituel laisserait voir le bout de sa pointe : macOS la pose entre deux points de l'écran.
    static let settling = 0.7
    var onClick: () -> Void = {}

    /// Plus qu'un trait de la flèche, qui fait 3,5 points de large. Ses deux chevrons sont à 5,5 points l'un de l'autre : à gauche du premier et à droite du
    /// second, il n'y a que le fond.
    private static let reach: CGFloat = 4.5
    /// La flèche part à peu près au moment où notre icône apprend qu'elle a bougé ; à l'écran, on la voit partir 5 à 30 ms plus tard.
    private static let delay = 0.015
    /// Ce que le verre efface de plus de chaque côté, car ce retard varie : la flèche avance de 3 points par image. Plus large, il toucherait la pastille
    /// à gauche, et l'icône suivante à droite.
    private static let slack: CGFloat = 8
    /// Place prête de chaque côté : la flèche glisse d'habitude de 35 points.
    private static let room: CGFloat = 45

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let view = ClickView()
    private var zone = CGRect.null

    init() {
        CoverWindow.prepare(panel)
        view.layer = CALayer()
        view.wantsLayer = true
        view.onClick = { [weak self] in self?.onClick() }
        panel.contentView = view
    }

    /// `from` et `to` : places du cache, à l'écran (origine en haut à gauche) ; la même si la flèche va bientôt partir : le verre l'attend. `isLight` : elle
    /// est claire, en ce moment.
    func show(from: CGRect, to: CGRect, lens: ArrowLens, isLight: Bool, in space: CGColorSpace, desktop: UInt64?) {
        let margin = Self.reach + Self.slack
        let area = from.union(to).insetBy(dx: -margin, dy: 0)
        // Assez large pour que la fenêtre n'ait pas à bouger avec le verre.
        if panel.isVisible == false || zone.contains(area) == false {
            zone = from.union(to).insetBy(dx: -Self.room, dy: 0).union(panel.isVisible ? zone : area)
        }
        // Il ne change rien sur ses deux bords, mais il lui faut les voir : c'est là qu'il prend ses couleurs.
        let whole = CGRect(x: 0, y: 0, width: to.width + 2 * margin, height: to.height)
        let map = CGImage.band(width: whole.width * lens.scale, edge: Self.reach * lens.scale, in: space)
        guard let ground = Glass.plain(whole, group: "tidybar.glisse"),
              let left = Glass.bent(whole, group: "tidybar.glisse", map: map, amount: -Self.reach),
              let right = Glass.bent(whole, group: "tidybar.glisse", map: map, amount: Self.reach) else { return }
        for moved in [left, right] { moved.compositingFilter = isLight ? "darkenBlendMode" : "lightenBlendMode" }

        let dots = CAShapeLayer(), path = CGMutablePath()
        for circle in Dots.circles(around: CGPoint(x: lens.center.x + margin, y: to.height - lens.center.y)) { path.addEllipse(in: circle) }
        dots.path = path
        dots.contentsScale = lens.scale
        // La couleur vient de la photo de la flèche, sauf si le fond d'écran a changé depuis.
        let color = isLight == lens.isLight ? lens.color.map { CGFloat($0) / 255 } : Array(repeating: isLight ? 0.92 : 0.12, count: 3)
        dots.fillColor = CGColor(colorSpace: space, components: color + [1])
        dots.isHidden = lens.ink == nil

        let glass = CALayer()
        glass.anchorPoint = .zero
        glass.bounds = whole
        glass.position = CGPoint(x: to.minX - margin - zone.minX, y: 0)
        glass.sublayers = [ground, left, right, dots]
        if from != to {
            // Une icône qui se change en pastille, ou en revient, paraît juste là où la flèche passe : à côté d'un trait, il n'y a alors plus que cette
            // icône. Tant que tout bouge, prendre donc les couleurs en haut et en bas de la barre. Ensuite, le verre respecte mieux le fond d'écran.
            let bands = BandLens(height: to.height, scale: lens.scale).map { Glass.bands($0, whole, group: "tidybar.glisse", in: space) } ?? []
            for band in bands {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.beginTime = CACurrentMediaTime() + 0.45
                fade.duration = 0.1
                fade.fillMode = .backwards
                band.opacity = 0
                band.add(fade, forKey: nil)
            }
            glass.sublayers = [ground, left, right] + bands + [dots]
            let slide = CASpringAnimation(keyPath: "position.x")
            slide.fromValue = from.minX - margin - zone.minX
            slide.stiffness = BarSpring.speed * BarSpring.speed
            slide.damping = 2 * BarSpring.damping * BarSpring.speed
            slide.duration = Self.settling
            slide.beginTime = CACurrentMediaTime() + Self.delay
            slide.fillMode = .backwards
            glass.add(slide, forKey: nil)
        }
        Glass.withoutAnimation { view.layer?.sublayers = [glass] }
        let frame = ArrowCoverGeometry.cocoaFrame(fromCG: zone, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if panel.isVisible == false {
            panel.orderFrontRegardless()
            if let desktop { Desktops.put(panel, in: desktop) }   // sinon elle peut revenir là où elle a servi la dernière fois
        }
        CATransaction.flush()   // tout de suite : une liste est peut-être en train de s'ouvrir, et retiendrait tout
    }

    /// Montre cette fenêtre, mais derrière le verre s'il est là : il efface ses points comme la flèche, et montre les siens à la place.
    func putBehind(_ other: NSPanel) {
        if panel.isVisible { other.order(.below, relativeTo: panel.windowNumber) } else { other.orderFrontRegardless() }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        Glass.withoutAnimation { view.layer?.sublayers = nil }
    }
}

/// Répond au premier clic, sans que Tidybar passe au premier plan.
final class ClickView: NSView {
    var onClick: () -> Void = {}
    override func mouseDown(with event: NSEvent) { onClick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private extension CGImage {
    /// Une carte qui décale tout de la même distance, sauf sur ses deux bords.
    static func band(width: CGFloat, edge: CGFloat, in space: CGColorSpace) -> CGImage? {
        let size = CGSize(width: width.rounded(), height: 4)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let still = CGColor(colorSpace: space, components: [0, 0, 1, 1]), let moved = CGColor(colorSpace: space, components: [1, 0, 1, 1]) else { return nil }
        context.setFillColor(still)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(moved)
        context.fill(CGRect(origin: .zero, size: size).insetBy(dx: edge.rounded(), dy: 0))
        return context.makeImage()
    }
}
#endif
