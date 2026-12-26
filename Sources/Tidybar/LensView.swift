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

/// Cache la flèche pendant qu'elle glisse : une icône vient d'arriver à sa droite, ou d'en partir. On ne sait pas où elle est à chaque image.
/// Le verre efface donc tout trait fin, où qu'il soit : il garde partout le plus sombre du fond et du même fond décalé de 3 points (le plus
/// clair, si la flèche est foncée). Les points glissent par-dessus.
final class SlideCover {
    /// macOS met 280 à 365 ms.
    static let duration = 0.4
    var onClick: () -> Void = {}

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

    /// `from` et `to` : places du cache, à l'écran (origine en haut à gauche). `isLight` : la flèche est claire, en ce moment.
    func show(from: CGRect, to: CGRect, lens: ArrowLens, isLight: Bool, in space: CGColorSpace, desktop: UInt64?) {
        let area = from.union(to).insetBy(dx: -4, dy: 0)
        zone = panel.isVisible ? zone.union(area) : area   // la flèche repart parfois avant d'être arrivée
        let whole = CGRect(origin: .zero, size: zone.size)
        let shift = CGImage.one([1, 0, 1, 1], in: space)   // partout : prendre la couleur 3 points plus loin
        guard let ground = Glass.plain(whole, group: "tidybar.glisse"),
              let moved = Glass.bent(whole, group: "tidybar.glisse", map: shift, amount: 3.3) else { return }
        moved.compositingFilter = isLight ? "darkenBlendMode" : "lightenBlendMode"

        let dots = CAShapeLayer(), path = CGMutablePath()
        for circle in Dots.circles(around: CGPoint(x: lens.center.x, y: to.height - lens.center.y)) { path.addEllipse(in: circle) }
        dots.path = path
        dots.contentsScale = lens.scale
        // La couleur vient de la photo de la flèche, sauf si le fond d'écran a changé depuis.
        let color = isLight == lens.isLight ? lens.color.map { CGFloat($0) / 255 } : Array(repeating: isLight ? 0.92 : 0.12, count: 3)
        dots.fillColor = CGColor(colorSpace: space, components: color + [1])
        dots.position = CGPoint(x: to.minX - zone.minX, y: 0)
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = from.minX - zone.minX
        slide.duration = 0.33
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dots.add(slide, forKey: nil)
        dots.isHidden = lens.ink == nil
        Glass.withoutAnimation { view.layer?.sublayers = [ground, moved, dots] }
        panel.setFrame(ArrowCoverGeometry.cocoaFrame(fromCG: zone, primaryHeight: NSScreen.screens.first?.frame.height ?? 0), display: false)
        panel.orderFrontRegardless()
        if let desktop { Desktops.put(panel, in: desktop) }   // sinon elle peut revenir là où elle a servi la dernière fois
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
    /// Une image d'une seule couleur.
    static func one(_ parts: [CGFloat], in space: CGColorSpace) -> CGImage? {
        guard let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let color = CGColor(colorSpace: space, components: parts) else { return nil }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return context.makeImage()
    }
}
#endif
