#if os(macOS)
import AppKit
import TidybarCore

/// L'icône de Tidybar dans la barre, à droite de celles à cacher. Elle a trois formes :
/// - normale : elle montre « … » ;
/// - repère : 1 point, invisible, le temps que les icônes voisines reviennent dans la barre, ou tant qu'un écran sans encoche est branché ;
/// - étirée : trop large pour tenir à droite de l'encoche. macOS la range alors derrière sa flèche, avec toutes
///   celles à sa gauche. C'est ce qui garde Météo cachée, même quand la barre aurait la place de la montrer.
final class OwnIcon: NSObject, NSMenuDelegate {
    let item: NSStatusItem
    /// Appelé quand la forme change : la flèche va bouger.
    var onChange: () -> Void = {}
    /// Appelé quand macOS la déplace, dès le début de l'animation : une autre icône est arrivée ou partie.
    var onMove: () -> Void = {}
    var log: (String) -> Void = { _ in }
    /// Faux si la flèche n'est pas recouverte : l'icône normale reste alors le seul accès à la liste.
    var mayStretch = false { didSet { apply() } }
    /// Se faire toute petite, le temps que les icônes voisines reviennent dans la barre.
    var makesRoom = false { didSet { apply() } }
    /// Vrai si s'étirer cache les voisines : se faire petite suffit alors à en ressortir quelques-unes.
    var hidesNeighbours: Bool { mayStretch && stretched != nil }

    /// Faux : elle se fait toute petite, et ne montre rien. macOS la met sur tous les écrans, et Tidybar ne sert que sur celui du Mac.
    var isShown = true { didSet { if isShown != oldValue, apply() == false { showImage() } } }

    /// Le cache large montre encore les « … » : ne pas les montrer aussi. En débranchant un écran, on verrait les siens traverser la barre, le temps que
    /// macOS la range.
    var isBlank = false { didSet { if isBlank != oldValue { showImage() } } }

    /// Son cadre à l'écran, connu sans interroger la barre. macOS le tient à jour même quand elle est cachée.
    var frame: NSRect? { (item.button?.window?.frame).flatMap { $0.width > 0 ? $0 : nil } }
    var midX: CGFloat? { frame?.midX }

    /// Écran où elle est. S'il y en a plusieurs, macOS ne donne sa place que sur celui dont l'utilisateur se sert.
    var screen: CGDirectDisplayID? {
        guard let frame else { return nil }
        return NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }?.tidyDisplayID
    }

    /// Vrai si la barre est foncée : ses icônes, et la flèche, y sont claires. macOS en décide d'après le fond d'écran.
    var isOnDark: Bool? { item.button?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]).map { $0 == .darkAqua } }

    private(set) var changedAt = Date.distantPast   // dernier changement de taille
    /// Vrai pendant que macOS refait la barre après un changement de taille : une lecture y serait fausse. `onChange`
    /// en fait refaire une juste après.
    var isChanging: Bool { Date().timeIntervalSince(changedAt) < 0.3 }
    private var stretched: CGFloat?   // longueur qui ne tient pas ; nil sans encoche, ou tant qu'on ne sait pas
    private var gaveUp = false
    private var doubtful = false         // une lecture vient de dire qu'il n'y a plus la place
    private var decisions: [Date] = []   // derniers changements décidés d'après la barre
    private static let pid = ProcessInfo.processInfo.processIdentifier

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.autosaveName = "TidybarToggle"
        item.button?.setAccessibilityTitle("Tidybar")
        item.button?.image = Self.dots(length: nil)
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let window = self.item.button?.window, note.object as? NSWindow === window else { return }
            self.laidAt = Date()
            self.noteSlide()
            self.onMove()
        }
    }

    /// Dernière fois que macOS a changé la place ou la taille de notre icône. La flèche arrive à la sienne 0,4 s plus tard.
    private(set) var laidAt = Date.distantPast
    /// Dernière fois que macOS a fait glisser les icônes sans qu'on le demande : une pastille est arrivée à droite de la nôtre, ou en est partie. macOS donne tout de suite
    /// la place finale, mais l'animation dure un tiers de seconde.
    private(set) var slidAt = Date.distantPast
    /// Vrai si les icônes ont pu bouger depuis moins d'une seconde.
    var wasMoving: Bool { Date().timeIntervalSince(max(laidAt, changedAt)) < 1 }
    private var lastMidX: CGFloat?
    private func noteSlide() {
        let now = midX
        if let now, let last = lastMidX, isChanging == false, (1..<100).contains(abs(now - last)) { slidAt = Date() }
        lastMidX = now
    }

    // MARK: - Barre cachée, en plein écran

    private var calledAt = Date.distantPast

    /// Fait revenir la barre cachée en 40 ms, sans toucher au curseur : macOS la montre pour le menu d'une icône, et celui-ci se ferme avant de
    /// s'afficher. À ne pas appeler pendant qu'une liste est ouverte, elle se fermerait. La barre repart ensuite comme après le menu de n'importe
    /// quelle app : parfois toute seule, parfois quand le curseur est monté puis redescendu.
    func callBar() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Tidybar", action: nil, keyEquivalent: "")
        menu.delegate = self
        // Au cas où macOS l'ouvrirait quand même : ne pas attendre que l'utilisateur le ferme.
        RunLoop.main.add(Timer(timeInterval: 0.1, repeats: false) { _ in menu.cancelTrackingWithoutAnimation() }, forMode: .common)
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
        calledAt = Date()
    }

    func menuWillOpen(_ menu: NSMenu) { menu.cancelTrackingWithoutAnimation() }

    /// La barre rappelée revient en fondu : attendre qu'elle soit tout à fait là avant de la photographier.
    func untilBarIsBack() async {
        let rest = calledAt.addingTimeInterval(0.25).timeIntervalSinceNow
        if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1e9)) }
    }

    // MARK: - Taille

    /// Ajuste la largeur d'après une lecture de la barre : la place libre dépend des icônes à droite de la nôtre.
    /// Vrai si elle change : la barre va bouger.
    func adapt(to snap: AXNode) -> Bool {
        let bar = midX.flatMap { OverflowModel.onScreen(snap, ownAt: $0, ownPID: Self.pid, ownName: "Tidybar") } ?? snap   // au bureau à l'écran
        // Flèche dépliée : les positions ne disent rien de la place qu'il reste.
        guard mayStretch, makesRoom == false, gaveUp == false, isChanging == false, OverflowModel.isCollapsed(bar) else { return false }
        let notch = MenuBarAX.notchZones(of: bar).first
        // L'utilisateur modifie sa barre : macOS sort toutes les icônes. Ne rien changer, la flèche reviendra ensuite.
        if stretched != nil, let notch, OverflowModel.isShowingAll(bar, ownPID: Self.pid, ownName: "Tidybar", notch: notch) { return false }
        let wanted: CGFloat?
        var isForgotten = false   // trop large, macOS nous oublie complètement : revenir à la forme normale
        if let frame = OverflowModel.ownGroupFrame(in: bar, ownPID: Self.pid, ownName: "Tidybar") {
            guard isSettled(frame.width, hidden: OverflowModel.isOwnHidden(in: bar, ownPID: Self.pid, ownName: "Tidybar")) else { return false }
            wanted = notch.flatMap { OverflowModel.stretchedLength(in: bar, ownPID: Self.pid, ownName: "Tidybar", notch: $0) }
        } else if stretched != nil {
            isForgotten = true
            wanted = nil
        } else {
            return false
        }
        guard wanted != stretched else { doubtful = false; return false }
        // Rétrécir ferait revenir Météo dans la barre : le faire seulement si deux lectures de suite le demandent.
        if wanted == nil && doubtful == false {
            doubtful = true
            onChange()   // relire bientôt
            return false
        }
        doubtful = false
        gaveUp = isForgotten
        // Sécurité : si nos propres changements en provoquent d'autres, s'arrêter plutôt que faire bouger la barre sans fin.
        decisions = decisions.filter { Date().timeIntervalSince($0) < 20 } + [Date()]
        guard decisions.count <= 4 else {
            if decisions.count == 5 {
                log("icône de Tidybar : trop de changements, elle attend que la barre se calme")
                DispatchQueue.main.asyncAfter(deadline: .now() + 21) { [weak self] in self?.onChange() }   // et réessaie
            }
            return false
        }
        stretched = wanted
        log("icône de Tidybar : \(wanted.map { "étirée, \(Int($0)) points" } ?? (gaveUp ? "oubliée par macOS, elle ne s'étire plus" : "pas étirée, faute de place ou d'encoche"))")
        return apply()
    }

    /// Faux si la barre était en train de bouger pendant la lecture : notre icône n'y a pas encore sa taille, ou est à
    /// moitié rangée, et la place calculée serait fausse. Toute petite, elle tient toujours : elle n'est jamais rangée.
    private func isSettled(_ width: CGFloat, hidden: Bool) -> Bool {
        if item.length < 0 { return true }   // forme normale, dont macOS choisit la largeur
        return width < 30 ? hidden == false : abs(width - item.length) <= 20
    }

    @discardableResult
    private func apply() -> Bool {
        let length = mayStretch && stretched != nil ? (makesRoom ? 1 : stretched!) : isShown ? NSStatusItem.squareLength : 1
        guard item.length != length else { return false }
        changedAt = Date()
        showImage(length)
        item.length = length
        onChange()
        return true
    }

    /// Étirée, elle montre aussi ses « … », à droite : si une icône à sa droite s'en va, elle peut tenir un moment dans la barre.
    private func showImage(_ length: CGFloat? = nil) {
        let length = length ?? item.length
        item.button?.image = length == 1 ? nil : isShown == false || isBlank ? NSImage(size: NSSize(width: 18, height: 18)) : Self.dots(length: length > 1 ? length : nil)
    }

    /// « … » normal ou, pour une icône étirée, dessiné à son extrémité droite.
    private static func dots(length: CGFloat?) -> NSImage? {
        guard let length else {
            let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Tidybar")
            image?.isTemplate = true
            return image
        }
        let image = NSImage(size: NSSize(width: length, height: 18), flipped: false) { bounds in
            NSColor.black.setFill()
            let end = CGRect(x: bounds.maxX - 22, y: bounds.minY, width: 22, height: bounds.height)
            for circle in Dots.circles(in: end) { NSBezierPath(ovalIn: circle).fill() }
            return true
        }
        image.isTemplate = true
        return image
    }
}
#endif
