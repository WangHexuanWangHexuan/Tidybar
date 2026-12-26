#if os(macOS)
import AppKit
import TidybarCore

/// Le cache large, pour quand un écran sans encoche est branché à côté de celui du Mac. macOS montre les mêmes icônes sur les deux : en
/// s'étirant, la nôtre laisserait un trou sur l'autre écran, où tout tient. Elle se fait donc toute petite, et reste vide : Tidybar ne se voit pas là-bas.
/// Sur l'écran du Mac, ce cache efface tout ce qui est à gauche d'elle, la flèche comme les icônes, et montre les « … ».
///
/// Il n'a presque rien à lire. Son bord droit est celui de notre icône, dont macOS donne toujours la place. Son bord gauche est l'encoche ou, si
/// les menus de l'app la dépassent, leur fin : la seule chose à demander, une fois par app.
final class BandCover {
    var onClick: () -> Void = {}
    var log: (String) -> Void = { _ in }
    private(set) var isActive = false
    /// Celui de l'encoche.
    private(set) var screen: CGDirectDisplayID?
    /// Les icônes sont sorties à la demande de l'utilisateur : ne garder que la place des « … ».
    var stepsAside = false { didSet { if stepsAside != oldValue { layAll() } } }
    /// Vrai si la barre de cet écran est foncée. Sert aux bureaux dont on ne sait encore rien.
    var isOnDark = true

    private let own: OwnIcon
    private var strip = CGRect.null                  // la barre à droite de l'encoche (origine en haut à gauche)
    private var baseline: CGFloat = 0                // son bas, où notre icône est posée (origine en bas à gauche)
    private var lens: BandLens?
    private var space = CGColorSpaceCreateDeviceRGB()   // couleurs de l'écran
    private var places: [UInt64: BandPlace] = [:]    // une par bureau, comme les barres
    private var full = Set<UInt64>()                 // bureaux qui sont des apps en plein écran
    /// La barre y reste-t-elle toujours ? D'après la dernière fois. D'habitude, macOS l'y cache jusqu'à ce que le curseur monte tout en haut, mais avec
    /// deux écrans, il peut la laisser.
    private var fullKeepsBar = UserDefaults.standard.object(forKey: "fullKeepsBar") as? Bool ?? true {
        didSet { if fullKeepsBar != oldValue { UserDefaults.standard.set(fullKeepsBar, forKey: "fullKeepsBar") } }
    }
    private var barIsHidden = false                  // dans le bureau qu'on voit
    private var desktop: UInt64?                     // celui qu'on voit
    private var enteredAt = Date.distantPast         // arrivée dans ce bureau, ou retour sur cet écran
    private var appChangedAt = Date.distantPast      // autre app au premier plan : d'autres menus
    private var awayMidX: CGFloat?                   // milieu de notre icône sur l'autre écran, si l'utilisateur s'en sert
    private var leftAt = Date.distantPast            // depuis quand
    private var lag: (shift: CGFloat, at: Date)?     // les icônes glissent : retard sur leur nouvelle place
    private var isFaded = false                      // Mission Control efface la barre
    private var menusEnds: [pid_t: CGFloat] = [:]    // fin des menus de chaque app, depuis le bord gauche de l'écran
    /// Du bout du cache au bord droit de l'écran, la dernière fois qu'on l'a su. Brancher un écran n'y change rien, mais emmène souvent notre icône.
    private var fromRight: CGFloat?
    private var isLast = false                       // il va laisser sa place : notre icône s'étire déjà, ne plus la suivre
    private var arrangedAt = Date.distantPast        // un écran est arrivé ou parti
    /// macOS range alors la barre, et pose notre icône à deux ou trois endroits, parfois sur l'autre écran. On sait déjà où finir : ne pas l'y suivre.
    private var isArranging: Bool { fromRight != nil && Date().timeIntervalSince(arrangedAt) < 0.5 }
    private var leftEdge: CGFloat = 0                // de l'écran
    private var notch: CGFloat = 0                   // milieu de l'encoche
    private var menuOwner: pid_t?                    // celle dont la barre montre les menus
    private var doubts: [CGFloat] = []               // où commencent peut-être les icônes, d'après des copies de la barre qui se contredisent
    private let shield = MouseShield(), door = MouseShield()   // retiennent la souris quand la fenêtre du cache la laisse passer
    private var current: BandPlace? { desktop.flatMap { places[$0] } }

    init(own: OwnIcon) {
        self.own = own
        UserDefaults.standard.removeObject(forKey: "menus")   // d'une ancienne version : places fausses si l'écran du Mac change de côté
        door.onClick = { [weak self] in self?.onClick() }
    }

    /// Faux si aucun écran n'a d'encoche. Déjà posé, il reste, et suit son écran : à l'arrivée ou au départ d'un autre, macOS le change souvent de place,
    /// et l'annonce parfois deux fois à cinq secondes d'écart. L'enlever, même un instant, laisserait voir la flèche. `isLast` : il va laisser sa place, et
    /// notre icône est déjà en train de s'étirer ; ne pas la suivre.
    func start(isLast: Bool = false) -> Bool {
        guard let screen = NSScreen.withNotch, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, let primary = NSScreen.screens.first else { return false }
        let height = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        guard let lens = BandLens(height: height, scale: screen.backingScaleFactor) else { return false }
        let space = screen.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB(), shift = isActive ? screen.frame.maxX - strip.maxX : 0
        if isActive, lens != self.lens || CFEqual(space, self.space) == false { places.values.forEach { $0.view.forget() } }
        self.lens = lens
        self.space = space
        self.screen = screen.tidyDisplayID
        strip = CGRect(x: screen.frame.maxX - right.width, y: primary.frame.maxY - screen.frame.maxY, width: right.width, height: height)
        baseline = screen.frame.maxY - height
        leftEdge = screen.frame.minX
        notch = (leftEdge + left.width + strip.minX) / 2
        isActive = true
        self.isLast = isLast
        arrangedAt = Date()
        awayMidX = nil
        lag = nil
        for place in places.values {
            place.end = place.end.map { $0 + shift }
            place.menusEnd = place.menusEnd.map { $0 + shift }
        }
        enterDesktop()
        follow(moved: true)
        layAll()
        showDots()
        for delay in [0.05, 0.2, 0.55, 0.9] {   // macOS déplace parfois nos fenêtres après l'annonce ; et où est notre icône, une fois tout rangé ?
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.follow(moved: true)
                self?.layAll()
            }
        }
        return true
    }

    /// Où finirait le cache large. À dire tant que l'autre sert : quand un écran arrive, notre icône est déjà partie dessus.
    func remember(end: CGFloat, on screen: CGDirectDisplayID?) {
        guard isActive == false, let bounds = screen.map({ CGDisplayBounds($0) }), (bounds.minX...bounds.maxX).contains(end) else { return }
        fromRight = bounds.maxX - end
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        menuOwner = nil
        screen = nil
        for place in places.values { place.panel.orderOut(nil) }
        places = [:]
        desktop = nil
        awayMidX = nil
        lag = nil
        gap = nil
        isUnderCurtain = false
        barSlides = false
        holdMouse()
    }

    /// Montre cette fenêtre, mais dessous : elle va prendre la place du cache large.
    func putBehind(_ other: NSPanel) {
        if let panel = current?.panel, panel.isVisible { other.order(.below, relativeTo: panel.windowNumber) } else { other.orderFrontRegardless() }
    }

    /// À appeler souvent : ne fait rien si rien n'a changé.
    func tick() {
        guard isActive else { return }
        enterDesktop()
        checkApp()
        follow(moved: false)
        layAll()   // au cas où macOS aurait déplacé nos fenêtres avec leur écran
        showDots()
    }

    // MARK: - Une place par bureau

    /// Passe au bureau qui est à l'écran. Chacun a déjà son cache : quand l'utilisateur passe de l'un à l'autre, on voit les deux barres à la fois.
    func enterDesktop() {
        guard isActive, let desktops = Desktops.on(screen) else { return }
        followScreen()
        full = desktops.full
        for id in desktops.all + [desktops.current] where places[id] == nil { add(id) }
        for gone in places.keys where desktops.all.contains(gone) == false && gone != desktops.current {   // bureau supprimé, ou fin du plein écran
            places.removeValue(forKey: gone)?.panel.orderOut(nil)
        }
        guard desktop != desktops.current else { return }
        if let left = desktop, full.contains(left) {
            // Si ce plein écran se termine, macOS ramène sa fenêtre ici : l'éteindre, puis la rallumer s'il existe encore.
            setBar(false, in: left)
            places[left]?.panel.alphaValue = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.fullKeepsBar, self.desktop != left, Desktops.on(self.screen)?.all.contains(left) == true else { return }
                self.setBar(true, in: left)
            }
        }
        desktop = desktops.current
        enteredAt = Date()
        setBar(full.contains(desktops.current) == false || fullKeepsBar, in: desktops.current)
        holdMouse()
        showDots()
        measureMenus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.tick() }   // si notre icône n'a pas bougé
    }

    /// Quand on débranche l'autre écran, macOS change celui-ci de place 150 ms avant qu'AppKit l'apprenne : le suivre tout de suite, sinon la flèche se
    /// verrait d'ici là. `start` refera ensuite tous les calculs.
    private func followScreen() {
        guard let screen else { return }
        let now = CGDisplayBounds(screen), x = now.maxX - strip.maxX, y = now.minY - strip.minY
        guard abs(now.width - (strip.maxX - leftEdge)) < 1, x != 0 || y != 0 else { return }
        strip = strip.offsetBy(dx: x, dy: y)
        baseline -= y
        leftEdge += x
        notch += x
        arrangedAt = Date()
        for place in places.values {
            place.end = place.end.map { $0 + x }
            place.menusEnd = place.menusEnd.map { $0 + x }
        }
        layAll()
    }

    private func add(_ id: UInt64) {
        let place = BandPlace(), like = current
        place.view.onClick = { [weak self] in self?.onClick() }
        place.end = like?.end ?? fromRight.map { strip.maxX - $0 }
        place.menusEnd = like?.menusEnd ?? Self.menuApp.flatMap { known(for: $0) }
        if place.menusEnd == nil, fromRight != nil {   // un écran vient d'être branché : tout glisse, et une lecture va suivre
            place.menusEnd = strip.minX
            place.isGuess = true
        }
        place.isOnDark = full.contains(id) ? true : like?.isOnDark
        place.hasBar = full.contains(id) == false || fullKeepsBar
        places[id] = place
        lay(place)
        place.panel.alphaValue = 0   // la montrer là-bas, sans qu'elle passe par ce bureau-ci
        place.panel.orderFrontRegardless()
        Desktops.put(place.panel, in: id)
        if place.hasBar { place.panel.alphaValue = 1 }
    }

    /// D'après une lecture de toute la barre : où sont notre icône et la fin des menus dans les bureaux où l'utilisateur n'est pas. macOS arrondit
    /// ces places : on ne prend que l'écart avec celle du bureau à l'écran, dont notre icône donne la vraie.
    func learn(from bar: AXNode) {
        guard isActive, isLast == false, let all = Desktops.on(screen)?.all else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        func ours(_ copy: AXNode) -> CGFloat? {
            guard OverflowModel.isOwnInPlace(in: copy, ownPID: pid, ownName: "Tidybar") else { return nil }
            return OverflowModel.ownGroupFrame(in: copy, ownPID: pid, ownName: "Tidybar")?.maxX
        }
        func start(_ copy: AXNode) -> CGFloat? { OverflowModel.firstShown(in: copy, ownPID: pid, ownName: "Tidybar").map { $0 - 6 } }
        if let desktop, awayMidX == nil, let x = own.midX { Desktops.bars.learn(desktop, in: bar, ownAt: x, ownPID: pid, ownName: "Tidybar") }
        var there: [UInt64: AXNode] = [:]
        for id in all { there[id] = Desktops.bars.copy(of: id, in: bar, ownPID: pid, ownName: "Tidybar") }
        let rounded = desktop.flatMap { there[$0] }.flatMap(ours), error = rounded.flatMap { r in current?.end.map { $0 - r } } ?? 0
        for (id, copy) in there {
            guard let place = places[id], let end = ours(copy) else { continue }
            // Dans ce bureau-ci, notre icône dit mieux. Sauf si elle est sur l'autre écran.
            let isSeen = id == desktop && awayMidX == nil
            if isSeen == false || place.end == nil { place.end = end + (abs(error) < 1 ? error : 0) }
            // Un écran vient d'arriver : tout glisse encore, et une pastille dépasserait. `checkBand` lit de nouveau la barre ensuite.
            let isMoving = place.menusEnd != nil && Date().timeIntervalSince(arrangedAt) < 1.5
            if isMoving == false, isSeen == false || place.menusEnd == nil || place.isGuess {
                place.isGuess = false
                place.menusEnd = start(copy) ?? place.menusEnd
            }
        }
        if let place = current, there[desktop ?? 0] == nil {   // au lancement, si l'utilisateur est sur l'autre écran : laquelle est la bonne ?
            let copies = OverflowModel.copies(of: bar)
            if place.end == nil { place.end = copies.compactMap(ours).max() }
            if place.menusEnd == nil {
                doubts = copies.compactMap(start).sorted()
                place.menusEnd = doubts.last   // sans risque d'effacer un menu, le temps que `check` regarde
            }
        }
        layAll()
    }

    /// macOS vient de déplacer notre icône (`moved`), ou l'a peut-être fait. Sur l'autre écran, elle ne dit rien de sa place ici, mais bouge d'autant :
    /// l'heure ou une icône, à sa droite, a changé de largeur.
    func follow(moved: Bool) {
        guard isActive, isLast == false, isArranging == false, let frame = own.frame, let here = own.screen else { return }
        guard here == screen else {
            checkApp()
            // Mais pas en y arrivant, où macOS la pose parfois à côté puis la corrige, ni pour d'autres menus : ils ne changent rien ici.
            let isSure = Date().timeIntervalSince(max(leftAt, appChangedAt)) > 0.6
            if let last = awayMidX, isSure, (1..<100).contains(abs(frame.midX - last)) { slide(by: frame.midX - last) }
            let isLeaving = awayMidX == nil
            awayMidX = frame.midX
            if isLeaving {
                leftAt = Date()
                showDots()
            }
            return
        }
        if awayMidX != nil {   // de retour sur cet écran
            awayMidX = nil
            enteredAt = Date()
            showDots()
            measureMenus()
            // macOS l'y pose en deux ou trois fois, et n'annonce pas toujours la dernière.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.follow(moved: true) }
        }
        guard abs(frame.minY - baseline) < 2, let place = current else { return }
        // macOS annonce un nouveau bureau 40 ms avant d'y mettre notre icône : d'ici là, sa place est celle de l'ancien.
        let isEntering = Date().timeIntervalSince(enteredAt) < 0.35
        guard moved || isEntering == false else { return }
        guard let old = place.end, isEntering == false else { return settle(place, at: frame.maxX) }
        let shift = frame.maxX - old
        guard abs(shift) >= 1 else { return }
        checkApp()
        guard Date().timeIntervalSince(appChangedAt) < 1 || abs(shift) > 60 else { return slide(by: shift) }
        // D'autres menus : dans ce bureau seulement, macOS range notre icône derrière la flèche, ou l'en ressort. Garder le plus large des deux
        // caches le temps que tout glisse.
        if shift > 0 { return settle(place, at: frame.maxX) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.awayMidX == nil, self.current === place, let now = self.own.frame, abs(now.minY - self.baseline) < 2 else { return }
            self.settle(place, at: now.maxX)
        }
    }

    private func settle(_ place: BandPlace, at end: CGFloat) {
        guard place.end != end else { return }
        place.end = end
        lay(place)
    }

    /// Les icônes de tous les bureaux glissent un tiers de seconde vers leur nouvelle place, annoncée dès le début : le cache les accompagne.
    private func slide(by shift: CGFloat) {
        let late = lagNow
        for place in places.values { place.end = place.end.map { $0 + shift } }
        lag = isFaded ? nil : (late + shift, Date())
        step()
    }

    private func step() {
        layAll()
        guard lagNow != 0 else { return lag = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in self?.step() }
    }

    private var lagNow: CGFloat {
        guard let lag else { return 0 }
        let part = CGFloat(Date().timeIntervalSince(lag.at) / 0.33)
        return part < 1 ? lag.shift * (1 - part * part * (3 - 2 * part)) : 0
    }

    private func layAll() { places.values.forEach(lay) }

    private func lay(_ place: BandPlace) {
        guard let last = place.end, let lens else { return }
        if place === current { fromRight = strip.maxX - last }
        let end = last - lagNow, start = ArrowCoverGeometry.bandStart(notchEnd: strip.minX, menusEnd: stepsAside ? nil : place.menusEnd, end: end)
        place.show(CGRect(x: start - BandLens.soft, y: strip.minY, width: end - start + BandLens.soft, height: strip.height), lens, in: space)
        if place === current, gap != nil || isUnderCurtain { holdMouse() }
    }

    // MARK: - Les menus de l'app

    /// L'app dont la barre montre les menus : celle de devant, sauf si elle n'en a pas. Ce que macOS en dit (`menuBarOwningApplication`) retarde parfois.
    private static var menuApp: NSRunningApplication? {
        let workspace = NSWorkspace.shared
        return workspace.frontmostApplication.flatMap { $0.activationPolicy == .regular ? $0 : nil } ?? workspace.menuBarOwningApplication
    }

    /// Une autre app est peut-être passée au premier plan.
    func checkApp() {
        guard isActive, let owner = Self.menuApp?.processIdentifier, owner != menuOwner else { return }
        menuOwner = owner
        appChangedAt = Date()
        measureMenus()
    }

    /// Les menus de l'app, à gauche, dépassent parfois l'encoche : ne pas les effacer. Les demander allume la pastille d'activité de macOS, qui se verrait
    /// sur l'autre écran : une fois par version de chaque app. Puis à chaque ouverture de la liste (`again`), qui l'allume de toute façon.
    func measureMenus(again: Bool = false) {
        if isActive == false, again { return noteMenus() }
        guard isActive, awayMidX == nil, own.screen == screen, let place = current, let app = Self.menuApp else { return }
        let pid = app.processIdentifier, key = Self.key(of: app), left = leftEdge, known = known(for: app)
        if let known {
            setMenus(known, in: place)
            if again == false { return }
        }
        Task { @MainActor in
            for delay in known == nil ? [0, 1.5] : [0] {   // une app qui démarre n'a pas encore tous ses menus
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
                guard let end = await MenuBarAX.menusEnd(of: pid) else { continue }
                if self.menusEnds[pid] != end - left {
                    self.menusEnds[pid] = end - left
                    if let key { Self.save(end - left, for: key) }
                    self.log("menus de \(app.localizedName ?? "l'app") jusqu'à x \(Int(end))")
                }
                guard self.current === place, self.leftEdge == left, Self.menuApp?.processIdentifier == pid else { return }
                self.setMenus(end, in: place)
            }
        }
    }

    /// Le cache ne sert pas, mais la liste s'ouvre : retenir où finissent les menus de l'app, pour le jour où un grand écran sera branché.
    private func noteMenus() {
        guard let screen = NSScreen.withNotch, own.screen == screen.tidyDisplayID, let app = Self.menuApp, let key = Self.key(of: app) else { return }
        let pid = app.processIdentifier, left = screen.frame.minX
        Task { @MainActor in
            guard let end = await MenuBarAX.menusEnd(of: pid), self.isActive == false, self.menusEnds[pid] != end - left else { return }
            self.menusEnds[pid] = end - left
            Self.save(end - left, for: key)
        }
    }

    private func setMenus(_ end: CGFloat, in place: BandPlace) {
        // Des menus plus longs repoussent les icônes, qui glissent par-dessus : attendre qu'elles soient passées pour les montrer.
        let rest = 0.4 - Date().timeIntervalSince(appChangedAt), owner = menuOwner
        if rest > 0, let old = place.menusEnd, end > max(old, strip.minX) {
            DispatchQueue.main.asyncAfter(deadline: .now() + rest) { [weak self] in
                if let self, self.menuOwner == owner { self.setMenus(end, in: place) }
            }
            return
        }
        place.isGuess = false
        guard place.menusEnd != end else { return }
        place.menusEnd = end
        lay(place)
    }

    /// Fin des menus de cette app, si on l'a déjà demandée.
    private func known(for app: NSRunningApplication) -> CGFloat? {
        let saved = Self.key(of: app).flatMap { UserDefaults.standard.dictionary(forKey: Self.menusKey)?[$0] as? Double }
        return (menusEnds[app.processIdentifier] ?? saved.map { CGFloat($0) }).map { $0 + leftEdge }
    }
    private static let menusKey = "menus2"

    private static func key(of app: NSRunningApplication) -> String? {
        guard let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
        return "\(id) \(Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") ?? "")"
    }
    private static func save(_ end: CGFloat, for key: String) {
        var all = UserDefaults.standard.dictionary(forKey: menusKey) ?? [:]
        if all.count > 200 { all = [:] }   // anciennes versions, apps enlevées : tout réapprendre
        all[key] = Double(end)
        UserDefaults.standard.set(all, forKey: menusKey)
    }

    // MARK: - Mission Control

    /// Mission Control s'ouvre, est là, ou se ferme : le fond d'écran glisse derrière la barre.
    var barSlides = false {
        didSet {
            guard barSlides != oldValue else { return }
            slideTurn += 1
            let mine = slideTurn
            if barSlides { return showSides(true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in   // son bord finit de passer
                if let self, mine == self.slideTurn { self.showSides(false) }
            }
        }
    }
    private var slideTurn = 0
    /// Pas en plein écran : la barre y est noire, sans bord à montrer. Et quand Mission Control rétrécit la fenêtre du cache avec tout le bureau, ce qui
    /// prend ses couleurs loin de là ne les trouve plus.
    private func showSides(_ shown: Bool) {
        for (id, place) in places where shown == false || full.contains(id) == false { place.view.showSides(shown) }
    }

    // MARK: - Les « … »

    /// Mission Control efface la barre, puis la rend. Le fond suit tout seul ; les « … », que Tidybar dessine, s'effacent avec elle.
    func fade(_ away: Bool) {
        guard isActive, away != isFaded else { return }
        isFaded = away
        showDots(over: away ? 0.17 : 0.2, .easeOut)
    }

    /// Ce que macOS dit de la barre du bureau qu'on voit, ou nil s'il n'en montre aucune. Peut être répété.
    func barHides(_ answer: Bool?) {
        guard isActive, let desktop else { return }
        let isHidden = answer ?? full.contains(desktop)
        barIsHidden = isHidden
        guard full.contains(desktop) else { return setBar(isHidden == false, in: desktop) }
        if answer == true { fullKeepsBar = false }
        if isHidden || NSEvent.mouseLocation.y > baseline - 10 { return setBar(isHidden == false, in: desktop) }
        // Ou l'utilisateur quitte ce plein écran : macOS l'annonce aussi, mais elle ne revient pas.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isActive, self.desktop == desktop, self.barIsHidden == false else { return }
            self.fullKeepsBar = true
            self.setBar(true, in: desktop)
        }
    }

    private func setBar(_ isThere: Bool, in desktop: UInt64) {
        guard let place = places[desktop], place.hasBar != isThere else { return }
        place.hasBar = isThere
        if isThere { place.panel.alphaValue = 1 }
        showDots(over: 0.15)
        holdMouse()
        guard isThere == false else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if place.hasBar == false { place.panel.alphaValue = 0 } }
    }

    /// De la couleur des autres icônes, et pâles comme elles quand l'utilisateur se sert de l'autre écran.
    private func showDots(over duration: Double = 0, _ pace: CAMediaTimingFunctionName = .linear) {
        // Notre icône ne donne que la couleur de la barre où elle est, et met un moment à changer d'avis. Pour l'autre, voir `check`.
        if awayMidX == nil, Date().timeIntervalSince(enteredAt) > 0.35, let isOnDark = own.isOnDark { current?.isOnDark = isOnDark }
        for (id, place) in places {   // Mission Control n'efface pas la barre d'un plein écran : il l'emporte avec lui
            let opacity: Float = (isFaded && full.contains(id) == false) || place.hasBar == false ? 0 : awayMidX == nil ? 1 : 0.45
            place.view.showDots(CGColor(gray: place.isOnDark ?? isOnDark ? 0.95 : 0.05, alpha: 1), opacity, over: duration, pace)
        }
    }

    // MARK: - La souris

    /// Laisse passer la souris partout : Mission Control montre là les vignettes des bureaux.
    var letsMouseThrough = false { didSet { if letsMouseThrough != oldValue { holdMouse() } } }
    /// Le rideau est posé par-dessus, et la retient lui-même, sauf sur les « … ».
    var isUnderCurtain = false { didSet { if isUnderCurtain != oldValue { holdMouse() } } }
    /// Où elle peut atteindre une icône, et elle seule : sinon macOS répond que rien n'est là, et le clic simulé s'y perd.
    private var gap: ClosedRange<CGFloat>?

    /// Nil referme l'ouverture.
    func open(at icon: CGRect?) {
        let wanted = icon.map { $0.minX...$0.maxX }
        guard isActive, wanted != gap else { return }
        gap = wanted
        holdMouse()
    }

    /// D'habitude, la fenêtre du cache la retient. Pour une ouverture, elle la laisse passer, et d'autres, invisibles, la retiennent autour.
    private func holdMouse() {
        let isOff = isActive == false || letsMouseThrough || current?.hasBar != true, opens = gap != nil || isUnderCurtain
        if isOff == false, opens, let place = current {
            let bar = place.panel.frame, dots = bar.maxX - BandView.clickWidth
            door.hold(dots...bar.maxX, except: gap, in: bar)
            if isUnderCurtain { shield.hide() } else { shield.hold(min(bar.minX, dots)...dots, except: gap, in: bar) }
        }
        for place in places.values { place.panel.ignoresMouseEvents = isOff || opens || place.hasBar == false }
        if isOff || opens == false {
            shield.hide()
            door.hide()
        }
    }

    // MARK: - Pour les autres

    /// L'utilisateur se sert de l'autre écran, et vient de cliquer sur les « … ». macOS ouvrirait l'app choisie là-bas : passer d'abord à cet écran-ci,
    /// comme le fait tout clic dans sa barre. Celui-ci tombe dans l'encoche, où il n'y a jamais rien. Le curseur ne bouge pas à l'écran.
    @MainActor
    func takeOver() async {
        guard isActive, own.screen != screen else { return }
        let start = Date()
        await MenuBarMover.click(at: CGPoint(x: notch, y: strip.midY))
        while own.screen != screen, Date().timeIntervalSince(start) < 0.5 { try? await Task.sleep(nanoseconds: 4_000_000) }
        follow(moved: true)
        log("écran du Mac \(own.screen == screen ? "repris" : "pas repris") en \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }

    /// Où commencent les « … », seule partie qui réponde à un clic.
    var dotsStart: CGFloat? { current?.end.map { $0 - BandView.clickWidth } }

    /// Milieu des « … » à l'écran (origine en haut à gauche), pour les essais.
    var center: CGPoint { CGPoint(x: (current?.end ?? 0) - BandView.dotsAxis, y: strip.midY) }

    /// Ouvre un menu juste sous la barre, au-dessous des « … ».
    func popUp(_ menu: NSMenu) {
        guard let view = current?.view else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - BandView.clickWidth, y: -3), in: view)
    }

    /// Une photo de la barre tranche : la première copie qui n'a rien, ni menu ni icône, entre l'encoche et ses icônes. À défaut, la plus prudente reste.
    @available(macOS 14.0, *)
    @MainActor
    private func settleDoubts(_ place: BandPlace) async {
        guard let lens, let photo = await BarCamera.capture(strip, .bar), let bar = BarCamera.pixels(of: photo, in: space), current === place else { return }
        let right = doubts.first { start in
            bar.columns(Int(2 * lens.scale)..<Int((start - strip.minX) * lens.scale)).map { BandLens.remains(in: $0, scale: lens.scale) < 20 } ?? true
        }
        place.menusEnd = right ?? doubts.last
        doubts = []
        lay(place)
    }

    /// Vérifie, sur ce que l'utilisateur voit, que tout a disparu. Rend ce qui dépasse du fond, sur 255, ou nil si on ne peut rien en dire.
    /// S'il se sert de l'autre écran, en profite pour voir si les icônes d'ici sont claires ou foncées.
    @available(macOS 14.0, *)
    @MainActor
    func check() async -> Int? {
        func zone() -> CGRect? {
            guard isActive, isFaded == false, lag == nil, letsMouseThrough == false, let place = current, place.hasBar, place.panel.isVisible else { return nil }
            let zone = place.rect.insetBy(dx: BandLens.soft, dy: 0)
            return zone.width > 20 + BandView.clickWidth ? zone : nil
        }
        if doubts.isEmpty == false, let place = current { await settleDoubts(place) }
        guard let lens, let before = zone() else { return nil }
        let all = CGRect(x: before.minX, y: before.minY, width: strip.maxX - before.minX, height: before.height)
        guard let photo = await BarCamera.capture(all, .screen), let seen = BarCamera.pixels(of: photo, in: space), zone() == before,
              let hidden = seen.columns(0..<Int((before.width - BandView.clickWidth) * lens.scale)) else { return nil }
        if awayMidX != nil, let isLight = seen.columns(Int((before.width + 8) * lens.scale)..<seen.width).flatMap({ BandLens.hasLightIcons($0, scale: lens.scale) }) {
            isOnDark = isLight
            current?.isOnDark = isLight
            showDots()
        }
        return BandLens.remains(in: hidden, scale: lens.scale)
    }
}

/// Le cache dans un bureau.
private final class BandPlace {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let view = BandView()
    var end: CGFloat?        // bord droit : celui de notre icône
    var menusEnd: CGFloat?   // fin des menus de l'app
    var isGuess = false      // supposée, faute de mieux
    var hasBar = true        // faux en plein écran, tant que la barre est cachée
    var isOnDark: Bool?      // nil tant que l'utilisateur n'y est pas allé
    private(set) var rect = CGRect.null   // à l'écran, origine en haut à gauche

    init() {
        CoverWindow.prepare(panel)
        panel.ignoresMouseEvents = false   // retenir la souris : ce qui est dessous ne se voit pas
        panel.contentView = view
    }

    func show(_ rect: CGRect, _ lens: BandLens, in space: CGColorSpace) {
        let frame = ArrowCoverGeometry.cocoaFrame(fromCG: rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
        guard rect != self.rect || panel.frame != frame || view.isEmpty else { return }
        self.rect = rect
        panel.setFrame(frame, display: false)
        view.show(lens, size: rect.size, in: space)
    }
}

private final class BandView: NSView {
    /// Depuis le bord droit : milieu des « … », et largeur de ce qui ouvre la liste. Comme sur la flèche, à un vingtième de point près : brancher ou
    /// débrancher un écran ne les fait pas bouger.
    static let dotsAxis: CGFloat = 16, clickWidth: CGFloat = 27
    var onClick: () -> Void = {}
    private var bands: [CALayer] = [], sides: [CALayer] = []
    private var sidesShown = false
    private let dots = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    var isEmpty: Bool { bands.isEmpty }
    /// Les cartes sont à refaire : l'écran a changé de couleurs.
    func forget() { bands = [] }

    /// Un cache vivant met une image à paraître, sauf s'il est déjà là : celui-ci y est toujours, mais trop pâle pour se voir.
    private static let ready: Float = 0.01

    /// Pendant que le fond glisse derrière la barre : ne prendre ses couleurs qu'à la même hauteur (`SideLens`). Celui des deux caches qui s'en va
    /// attend un instant, le temps que l'autre soit là.
    func showSides(_ shown: Bool) {
        guard shown != sidesShown, sides.isEmpty == false else { return }
        sidesShown = shown
        Glass.withoutAnimation { (shown ? sides : bands).forEach { $0.opacity = 1 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.sidesShown == shown else { return }
            Glass.withoutAnimation { if shown { self.bands.forEach { $0.opacity = 0 } } else { self.sides.forEach { $0.opacity = Self.ready } } }
        }
    }

    func show(_ lens: BandLens, size: CGSize, in space: CGColorSpace) {
        let whole = CGRect(origin: .zero, size: size)
        Glass.withoutAnimation {
            func image(_ map: PixelGrid) -> CGImage? { BarCamera.image(from: map, in: space) }
            if bands.isEmpty {
                bands = [
                    Glass.bent(whole, group: "tidybar.haut", map: image(lens.top), amount: lens.reach),
                    Glass.bent(whole, group: "tidybar.bas", map: image(lens.bottom), amount: -lens.reach),
                ].compactMap { $0 }
                for map in bands.compactMap({ $0.sublayers?.first }) {
                    map.contentsScale = lens.scale
                    map.contentsCenter = lens.center   // étirer le milieu, pas les bords fondus
                }
                dots.contentsScale = lens.scale
            }
            for band in bands {
                band.frame = whole
                band.sublayers?.forEach { $0.frame = whole }   // la carte
            }
            // Prêtes d'avance : Mission Control ne laisse pas une image de retard.
            sides = SideLens(width: size.width, scale: lens.scale).map { side in
                [Glass.bent(whole, group: "tidybar.gauche", map: image(side.left), amount: -side.reach),
                 Glass.bent(whole, group: "tidybar.droite", map: image(side.right), amount: side.reach)].compactMap { $0 }
            } ?? []
            for band in bands { band.opacity = sidesShown && sides.isEmpty == false ? 0 : 1 }
            for side in sides { side.opacity = sidesShown ? 1 : Self.ready }
            layer?.sublayers = bands + sides + [dots]
            let path = CGMutablePath()
            for circle in Dots.circles(around: CGPoint(x: size.width - Self.dotsAxis, y: size.height / 2)) { path.addEllipse(in: circle) }
            dots.path = path
        }
    }

    func showDots(_ ink: CGColor, _ opacity: Float, over duration: Double, _ pace: CAMediaTimingFunctionName) {
        guard dots.fillColor != ink || dots.opacity != opacity else { return }
        Glass.withoutAnimation {
            if duration > 0 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = dots.presentation()?.opacity ?? dots.opacity
                fade.duration = duration
                fade.timingFunction = CAMediaTimingFunction(name: pace)
                dots.add(fade, forKey: "opacity")
            }
            dots.fillColor = ink
            dots.opacity = opacity
        }
    }

    override func mouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).x > bounds.maxX - Self.clickWidth { onClick() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#endif
