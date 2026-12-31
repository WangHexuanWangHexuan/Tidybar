#if os(macOS)
import AppKit
import TidybarCore

/// Rideau : une image figée de la barre des menus, posée dessus pendant que Tidybar déplie la flèche et
/// clique derrière. Il se retire tout seul après 30 secondes, quoi qu'il arrive.
/// La souris le traverse, sauf là où des icônes sont sorties : l'utilisateur ne les voit pas, un clic n'y ouvrirait pas ce
/// qu'il croit, et une icône qui arrive sous un curseur immobile montre son info-bulle.
final class BarCurtain {
    private let panel: NSPanel
    private let shield = MouseShield()
    /// Clic retenu par la protection de la souris.
    var onClick: () -> Void { get { shield.onClick } set { shield.onClick = newValue } }
    private var held: ClosedRange<CGFloat>?  // là où des icônes sont sorties, ou peuvent sortir
    private var gap: ClosedRange<CGFloat>?   // l'ouverture, sur l'icône visée
    private let view = CurtainView()
    private var turn = 0
    private var limit = Date.distantPast
    private var isOld = false
    private(set) var isFading = false
    var isUp: Bool { panel.isVisible && isFading == false }
    /// Vrai s'il cache toute la barre, et non un morceau.
    var coversAll: Bool { isUp && view.zone == nil }

    init() {
        panel = Self.layer(2)   // au-dessus des « … »
        panel.ignoresMouseEvents = true
        panel.contentView = view
    }

    /// Une fenêtre au-dessus de la barre, sur tous les bureaux.
    fileprivate static func layer(_ above: Int) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + above)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        return panel
    }

    /// Barre de l'écran principal, tant qu'aucune lecture n'a dit laquelle compte (origine en haut à gauche).
    static func mainStrip() -> CGRect? {
        guard let screen = NSScreen.screens.first else { return nil }
        let height = screen.frame.maxY - screen.visibleFrame.maxY
        return height > 0 ? CGRect(x: screen.frame.minX, y: 0, width: screen.frame.width, height: height) : nil
    }

    /// La barre telle que l'utilisateur la voit. Nil sans l'Enregistrement de l'écran.
    static func photograph(_ strip: CGRect?) async -> CGImage? {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), let strip else { return nil }
        return await BarCamera.capture(strip, .screen)
    }

    /// `icons` : là où des icônes peuvent sortir. Le reste de la barre, comme les menus de l'app et les « … », reste cliquable. `isOld` : la barre va changer
    /// derrière cette image. Le rideau s'effacera alors en fondu.
    func show(_ image: CGImage, over strip: CGRect, icons: ClosedRange<CGFloat>?, isOld: Bool = false) {
        guard let screen = NSScreen.screens.first else { return }
        turn += 1
        if isFading { clear() }
        self.isOld = isOld
        view.image = NSImage(cgImage: image, size: strip.size)
        view.zone = nil
        panel.setFrame(ArrowCoverGeometry.cocoaFrame(fromCG: strip, primaryHeight: screen.frame.height), display: true)
        panel.orderFrontRegardless()
        held = icons
        gap = nil
        holdMouse()
        stay()
        watch(turn)
    }

    /// Ne garde figé que ce morceau ; le reste de la barre redevient vivant. `firstIcon` : où commencent les icônes sorties.
    func narrow(to zone: ClosedRange<CGFloat>, firstIcon: CGFloat) {
        guard isUp else { return }
        view.zone = NSRect(x: zone.lowerBound - panel.frame.minX, y: 0, width: zone.upperBound - zone.lowerBound, height: panel.frame.height)
        let start = max(zone.lowerBound, firstIcon)
        held = held.map { min(start, $0.upperBound)...$0.upperBound }
        gap = nil
        holdMouse()
        stay()
    }

    /// Laisse la souris atteindre cette icône, et elle seule : sinon macOS répond que rien n'est là, et le clic simulé s'y perd.
    /// Nil referme l'ouverture.
    func open(at icon: CGRect?) {
        let wanted = icon.map { $0.minX...$0.maxX }
        guard isUp, wanted != gap else { return }
        gap = wanted
        holdMouse()
    }

    private func holdMouse() {
        if let held { shield.hold(held, except: gap, in: panel.frame) } else { shield.hide() }
    }

    /// Repousse la limite de 30 secondes, tant que quelqu'un s'en sert.
    func stay() { limit = Date().addingTimeInterval(30) }

    private func watch(_ mine: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.turn == mine else { return }
            if Date() >= self.limit { self.hide() } else { self.watch(mine) }
        }
    }

    func hide() {
        guard isFading == false else { return }
        turn += 1
        shield.hide()
        guard isOld, isUp else { return clear() }
        let mine = turn
        isFading = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if let self, self.turn == mine { self.clear() }
        })
    }

    private func clear() {
        isFading = false
        panel.orderOut(nil)
        NSAnimationContext.runAnimationGroup { context in   // arrête le fondu, s'il dure encore
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        view.image = nil
    }
}

/// Retient la souris dans un morceau de la barre, sans rien montrer, sauf à une ouverture : l'icône que Tidybar va toucher.
final class MouseShield {
    /// Clic sur ce morceau. Il n'atteint rien d'autre.
    var onClick: () -> Void = {}
    private let panels = [BarCurtain.layer(3), BarCurtain.layer(3)]   // à gauche et à droite de l'ouverture

    init() {
        for panel in panels {
            let view = ClickView()
            view.onClick = { [weak self] in self?.onClick() }
            panel.contentView = view
            panel.backgroundColor = NSColor(white: 0.5, alpha: 0.005)   // invisible, mais retient la souris
            panel.ignoresMouseEvents = false
        }
    }

    /// `bar` : cadre de la barre, origine en bas à gauche.
    func hold(_ zone: ClosedRange<CGFloat>, except gap: ClosedRange<CGFloat>?, in bar: NSRect) {
        let clamp = { (x: CGFloat) in min(max(x, zone.lowerBound), zone.upperBound) }
        let opening = gap.map { (clamp($0.lowerBound), clamp($0.upperBound)) } ?? (zone.upperBound, zone.upperBound)
        for (panel, part) in zip(panels, [(zone.lowerBound, opening.0), (opening.1, zone.upperBound)]) {
            guard part.1 - part.0 >= 1 else { panel.orderOut(nil); continue }
            panel.setFrame(NSRect(x: part.0, y: bar.minY, width: part.1 - part.0, height: bar.height), display: true)
            panel.orderFrontRegardless()
        }
    }

    func hide() { panels.forEach { $0.orderOut(nil) } }
}

private final class CurtainView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var zone: NSRect? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        zone?.clip()
        NSGraphicsContext.current?.imageInterpolation = .none
        image?.draw(in: bounds)
    }
}
#endif
