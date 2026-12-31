#if os(macOS)
import AppKit
import TidybarCore

/// Remplace la flèche de macOS par « … » : une petite fenêtre posée dessus efface la flèche et montre trois points de la même
/// couleur. Un clic ouvre la liste.
///
/// D'habitude, le cache est vivant (`LensView`) : macOS le recalcule à chaque image, il suit donc la barre dans toutes ses
/// animations. Une photo prise au lancement suffit, pour savoir où sont les traits de la flèche. À défaut, le cache est un dessin
/// figé, à refaire quand le fond change. Dans les deux cas, il faut l'autorisation Enregistrement de l'écran.
///
/// Vivant, il y a une fenêtre par bureau : la flèche n'est pas toujours au même endroit dans chacun, et, quand l'utilisateur passe de l'un à
/// l'autre, on voit les deux barres à la fois.
///
/// Avec un écran sans encoche à côté de celui du Mac, c'est le cache large qui sert (`BandCover`).
final class ArrowCover: NSObject {
    var onClick: () -> Void = {}
    var log: (String) -> Void = { _ in }
    /// Chaque lecture réussie de la barre, pour garder la liste des apps à jour.
    var onRead: (AXNode) -> Void = { _ in }
    /// Vrai quand les « … » sont dessinés sur la flèche. Sinon ils sont dans notre icône, à droite, et le cache efface seulement la flèche.
    private(set) var showsDots = false {
        didSet { if showsDots != oldValue { log(showsDots ? "« … » à la place de la flèche" : "« … » dans l'icône de Tidybar") } }
    }
    private var isLive = Glass.isAvailable   // sinon, dessin figé
    private var lens: LensPair?
    private var lensSpace = CGColorSpaceCreateDeviceRGB()   // couleurs de l'écran où il a été fait
    private var lensShape: Shape?       // la flèche pour laquelle `lens` a été fait
    private var shape: Shape?           // celle d'aujourd'hui
    private var lensIsRight = false     // vérifié à l'écran
    private var lensFailures = 0        // vérifications ratées de suite
    private var tries = 0               // essais de suite où la flèche n'était pas en place
    private var paused = false
    var isEnabled = false {
        didSet { isEnabled ? start() : stop() }
    }

    private let own: OwnIcon
    private let band: BandCover
    private var bandFails = false                      // vérifié à l'écran : il n'efface pas
    /// L'autre écran vient d'être débranché : le cache large reste posé, le temps que l'habituel se prépare dessous.
    private var isLeavingBand = false { didSet { own.isBlank = isLeavingBand } }
    /// Vrai si le cache large sert. Notre icône ne s'étire pas, et les icônes à sa gauche, sous lui, sont parfois déjà dans la barre.
    var isWide: Bool { band.isActive && isLeavingBand == false }
    /// Vrai si l'utilisateur ne voit aucune icône à gauche de la nôtre, même quand macOS leur trouve une place.
    var hidesNeighbours: Bool { isWide || own.hidesNeighbours }
    private var windows: [UInt64: CoverWindow] = [:]   // par bureau
    private var window = CoverWindow()                 // celle du bureau à l'écran, ou la seule
    private var desktop: UInt64?                       // celui à l'écran ; nil si la même fenêtre sert partout
    private var knownDesktops: Set<UInt64> = []        // à la dernière lecture de la barre
    private var arrowScreen: CGDirectDisplayID?        // écran où est la flèche
    private var enteredAt = Date.distantPast           // arrivée dans ce bureau
    private var appChangedAt = Date.distantPast        // dernier changement d'app au premier plan
    private var panel: NSPanel { window.panel }
    private var view: CoverView { window.view }
    private let slide = SlideCover()    // pendant que la flèche change de place
    private var isSliding = false
    private var slides = 0
    private var timer: Timer?
    private var lastRect: CGRect { get { window.rect } set { window.rect = newValue } }
    private var nextCapture = Date.distantPast   // quand refaire le dessin, si rien ne change d'ici là
    private var redraws = 0
    private var wallpapers: [URL?] = []          // fond d'écran de chaque écran, d'après macOS
    private var capturing = false
    /// Milieu de notre icône quand la place du cache était juste. Une valeur par écran : elle est toujours sur celui qui sert.
    private var lastOwnMidX: CGFloat? {
        get { isElsewhere ? awayMidX : window.ownMidX }
        set { if isElsewhere { awayMidX = newValue } else { window.ownMidX = newValue } }
    }
    private var awayMidX: CGFloat?
    /// Vrai si l'utilisateur se sert d'un autre écran que celui de la flèche : notre icône est là-bas, et la liste doit s'y ouvrir.
    var isElsewhere: Bool { (band.screen ?? arrowScreen).map { mine in own.screen.map { $0 != mine } == true } == true }
    private var ownIsReliable = false {   // vrai si elle correspond à ce que dit macOS
        didSet { if ownIsReliable != oldValue { log("repère de position fiable : \(ownIsReliable)") } }
    }
    private var isFolded = false        // à la dernière lecture : flèche repliée, et notre icône derrière elle
    private var staleReads = 0          // lectures de suite où la barre n'était pas à jour
    private var itemPIDs = Set<Int32>()
    private let backdrop = BackdropObserver()
    private var apps: NSKeyValueObservation?
    private var appearance: NSKeyValueObservation?
    var barIsChanging: Bool { backdrop.isActive }   // Mission Control, ou « Afficher le bureau »
    /// Vrai si la barre est cachée, comme en plein écran, sur l'écran dont l'utilisateur se sert.
    var barIsHidden: Bool { BackdropObserver.barIsHidden(at: own.screen.map { CGDisplayBounds($0).minY } ?? 0) }

    /// La flèche dans son cache. Tant que rien n'y change, les mêmes cartes servent, où qu'elle soit dans la barre.
    private struct Shape: Equatable {
        let arrow: CGRect, size: CGSize, scale: CGFloat, screen: CGDirectDisplayID?
    }

    init(own: OwnIcon) {
        self.own = own
        band = BandCover(own: own)
        super.init()
        band.onClick = { [weak self] in self?.onClick() }
        band.log = { [weak self] text in self?.log(text) }
        if isLive == false { panel.collectionBehavior = CoverWindow.everywhere }
        view.onClick = { [weak self] in self?.onClick() }
        slide.onClick = { [weak self] in
            self?.endSlide()
            self?.onClick()
        }

        backdrop.onChange = { [weak self] in self?.barChanged() }
        backdrop.onWallpaper = { [weak self] in self?.redrawSoon() }
        backdrop.onBar = { [weak self] in self?.checkBar() }
        backdrop.onDesktopGone = { [weak self] in
            guard let self, self.isEnabled else { return }
            if self.isWide { self.band.enterDesktop() } else { self.enterDesktop() }
        }
        own.onChange = { [weak self] in self?.refreshSoon() }   // notre icône a changé de taille : la flèche bouge
        own.onMove = { [weak self] in self?.follow() }

        // Relire la barre quand la flèche a pu apparaître ou disparaître.
        let center = NSWorkspace.shared.notificationCenter
        // Les notifications de lancement ignorent les apps sans icône dans le Dock, justement celles de la barre.
        apps = NSWorkspace.shared.observe(\.runningApplications, options: [.old, .new]) { [weak self] _, change in
            self?.appsChanged(added: change.kind == .insertion ? change.newValue ?? [] : [], removed: change.kind == .removal ? change.oldValue ?? [] : [])
        }
        appearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in self?.redrawSoon() }   // clair ou sombre
        center.addObserver(self, selector: #selector(appLeft(_:)), name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(wokeUp), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// Mission Control (F3) efface la barre, « Afficher le bureau » l'assombrit. Vivant, le cache reste et suit l'animation : sans
    /// flèche dessous, il ne se voit pas. Il laisse seulement passer les clics, pour les vignettes des bureaux. Figé, il ferait
    /// un petit carré : il disparaît tout de suite, et revient refait pour le nouveau fond.
    private func barChanged() {
        guard isEnabled else { return }
        if isWide {
            band.barSlides = barIsChanging
            band.letsMouseThrough = barIsChanging
            // En se refermant sur un plein écran, Mission Control ne rend pas la barre du bureau d'à côté.
            band.fade(backdrop.fadesBar || backdrop.showsFullScreen(on: band.screen))
            return
        }
        for window in [window] + windows.values { window.panel.ignoresMouseEvents = barIsChanging }
        if isSliding { endSlide() }
        if hasLens { show() } else { panel.orderOut(nil) }
        guard barIsChanging == false else { return }
        if hasLens == false { nextCapture = .distantPast }
        // Un bureau de plus ou de moins : relire la barre, pour que le cache y soit prêt.
        if desktop != nil, let all = Desktops.on(arrowScreen)?.all, Set(all) != knownDesktops { lastOwnMidX = nil }
        tick()
        redrawSoon()   // en rendant la barre, macOS déplace parfois la flèche un instant
    }

    /// En plein écran, la barre se cache souvent. Le petit cache, vivant, suit tout seul ; le large, lui, dessine ses « … ».
    private func checkBar() {
        guard isWide, backdrop.knowsBars, let screen = band.screen else { return }
        band.barHides(backdrop.hidesBar(at: CGDisplayBounds(screen).minY))
    }

    /// macOS vient de déplacer notre icône : une autre est arrivée à droite de la flèche, ou en est partie. La flèche bouge d'autant, et
    /// le cache la suit, sans lire la barre. C'est important : une lecture allume la pastille d'activité, qui décale la
    /// barre en s'éteignant 75 s plus tard, ce qui la faisait relire, et rallumer la pastille, sans fin.
    private func follow() {
        if isWide {
            if paused == false { band.follow(moved: true) }
            return
        }
        enterDesktop()
        guard isEnabled, paused == false, isFolded, ownIsReliable, own.hidesNeighbours, own.isChanging == false, lastRect.isNull == false,
              let now = own.midX, let last = lastOwnMidX, abs(now - last) >= 1, abs(now - last) < 100 else { return }
        let old = lastRect, shift = now - last
        window.shift(by: shift)
        awayMidX = awayMidX.map { $0 + shift }
        // L'utilisateur vient de changer de bureau, ou Mission Control efface la barre : rien ne glisse, la flèche est déjà là.
        guard isEntering == false, barIsChanging == false else {
            log("flèche en x \(Int(lastRect.minX)) dans ce bureau")
            window.place()
            return
        }
        log("la flèche glisse vers x \(Int(lastRect.minX))")
        // Une pastille ou une autre icône décale la barre de tous les bureaux ; les menus d'une app, seulement celle du sien.
        if Date().timeIntervalSince(appChangedAt) > 1 {
            for other in windows.values where other !== window {
                other.shift(by: shift)
                other.place()
            }
        }
        let wasExpected = isSliding && Date().timeIntervalSince(glassAt) > Self.glassDelay
        slides += 1
        isSliding = true
        let mine = slides
        if hasLens, let lens = lens?.lens(dots: window.dots) {
            slide.show(from: old, to: lastRect, lens: lens, isLight: own.isOnDark ?? lens.isLight, in: lensSpace, desktop: desktop)
        } else {
            panel.orderOut(nil)
        }
        func leaveGlass() {
            panel.orderOut(nil)
            window.place()
        }
        if wasExpected { leaveGlass() } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.glassDelay) { [weak self] in
                if mine == self?.slides { leaveGlass() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SlideCover.settling) { [weak self] in
            guard let self, mine == self.slides else { return }
            self.endSlide()
        }
    }

    private var glassAt = Date.distantPast   // quand le verre a été posé d'avance
    /// Temps qu'il met à paraître. D'ici là, le cache habituel reste.
    private static let glassDelay = 0.03

    /// À appeler avant de lire la barre : après une pause, cela allume la pastille d'activité, et la flèche glisse environ 100 ms plus tard.
    func barWillBeRead() {
        if MenuBarAX.sinceUse > 60 { expectSlide(within: 0.5) }
    }

    /// macOS éteint la pastille 72 à 79 s après le dernier usage de l'accessibilité : le verre est posé une seconde avant, à l'heure exacte, car `tick`
    /// ne passe que toutes les 1,5 s.
    private func expectPillOff(in delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, case let idle = MenuBarAX.sinceUse, (70.9..<75).contains(idle) else { return }
            self.expectSlide(within: 80 - idle)
        }
    }

    /// La pastille d'activité va s'allumer ou s'éteindre, d'ici ce délai. Le verre attend la flèche à sa place, sans que rien ne se voie. Posé trop tard, il
    /// laisserait le cache habituel l'étirer en traits clairs.
    private func expectSlide(within delay: Double) {
        guard isEnabled, isWide == false, paused == false, isSliding == false, barIsChanging == false, isEntering == false, own.hidesNeighbours, hasLens,
              panel.isVisible, lastRect.isNull == false, let lens = lens?.lens(dots: window.dots) else { return }
        slides += 1
        isSliding = true
        glassAt = Date()
        let mine = slides
        slide.show(from: lastRect, to: lastRect, lens: lens, isLight: own.isOnDark ?? lens.isLight, in: lensSpace, desktop: desktop)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.glassDelay) { [weak self] in
            guard let self, mine == self.slides else { return }
            self.panel.orderOut(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, mine == self.slides else { return }
            self.endSlide()   // rien n'a bougé
        }
    }

    /// La flèche est arrivée : le cache habituel reprend sa place, puis le verre s'en va.
    private func endSlide() {
        guard isSliding else { return }
        slides += 1
        isSliding = false
        window.place()
        if hasLens { show() } else {
            nextCapture = .distantPast
            tick()
        }
        let mine = slides
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, mine == self.slides else { return }
            self.slide.hide()
        }
    }

    // MARK: - Un cache par bureau

    /// macOS annonce le nouveau bureau, puis déplace notre icône 40 ms plus tard. D'ici là, sa place est encore celle de l'ancien.
    private var isEntering: Bool { Date().timeIntervalSince(enteredAt) < 0.3 }

    /// Passe à la fenêtre du bureau qui est à l'écran. Elle y est déjà, à sa place : d'habitude, rien ne bouge.
    private func enterDesktop() {
        guard isLive, let desktops = Desktops.on(arrowScreen) else { return }
        // Bureau supprimé, ou fin du plein écran : macOS en ramène les fenêtres ici. Deux caches l'un sur l'autre vident les points.
        for (gone, window) in windows where desktops.all.contains(gone) == false && gone != desktops.current && gone != desktop { drop(window, of: gone) }
        guard desktops.current != desktop else { return }
        let now = desktops.current
        if let old = desktop { leave(old, isFull: desktops.full.contains(old)) }
        if isSliding { endSlide() }
        slide.hide()
        if desktop == nil { windows = [now: window] } else { enteredAt = Date() }   // nil : au lancement
        desktop = now
        window = windows[now] ?? newWindow(in: now, like: window)
        window.panel.alphaValue = 1
        if hasLens { show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.follow() }   // si notre icône n'a pas bougé
        for (gone, window) in windows where desktops.all.contains(gone) == false && gone != now { drop(window, of: gone) }
    }

    private func drop(_ window: CoverWindow, of desktop: UInt64) {
        window.panel.orderOut(nil)
        windows[desktop] = nil
        log("bureau supprimé, son cache aussi")
    }

    /// L'utilisateur quitte un plein écran. S'il le ferme, macOS annonce le nouveau bureau quelques millièmes de seconde avant d'y mettre les
    /// fenêtres de l'ancien : celle du cache ne doit déjà plus se voir.
    private func leave(_ old: UInt64, isFull: Bool) {
        guard isFull, let window = windows[old] else { return }
        window.panel.alphaValue = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.enterDesktop()   // le retire si le bureau n'est plus là
            window.panel.alphaValue = 1
        }
    }

    /// Une seule fenêtre à nouveau : la flèche passe sur un autre écran, ou macOS ne sait plus faire de cache vivant.
    private func leaveDesktops() {
        for window in windows.values { window.panel.orderOut(nil) }
        windows = [:]
        desktop = nil
    }

    private func newWindow(in desktop: UInt64, like other: CoverWindow) -> CoverWindow {
        let window = CoverWindow()
        window.view.onClick = { [weak self] in self?.onClick() }
        window.rect = other.rect
        window.ownMidX = other.ownMidX
        window.dots = other.dots
        windows[desktop] = window
        if hasLens, let lens { window.show(lens, in: lensSpace) }
        window.place()
        return window
    }

    /// Met d'avance le cache des autres bureaux là où est leur flèche : il doit être juste dès que l'utilisateur y glisse. `snap` : lecture
    /// de toute la barre ; `here` : la copie du bureau à l'écran. On ne prend que les écarts entre les deux : macOS arrondit les positions,
    /// et un cache décalé d'un demi-point laisse deux traits pâles.
    private func placeOthers(in snap: AXNode, here: AXNode) {
        guard let desktop, hasLens, let all = Desktops.on(arrowScreen)?.all else { return }
        knownDesktops = Set(all)
        let pid = ProcessInfo.processInfo.processIdentifier
        func ours(_ copy: AXNode) -> CGFloat? { OverflowModel.ownGroupFrame(in: copy, ownPID: pid, ownName: "Tidybar")?.midX }
        guard let ownHere = ours(here), let arrowHere = OverflowModel.arrowFrame(in: here) else { return }
        if isElsewhere == false, let x = own.midX { Desktops.bars.learn(desktop, in: snap, ownAt: x, ownPID: pid, ownName: "Tidybar") }
        for id in all where id != desktop {
            guard let copy = Desktops.bars.copy(of: id, in: snap, ownPID: pid, ownName: "Tidybar"), let own = ours(copy), let arrow = OverflowModel.arrowFrame(in: copy),
                  OverflowModel.isOwnHidden(in: copy, ownPID: pid, ownName: "Tidybar"), OverflowModel.isSettled(copy, ownPID: pid, ownName: "Tidybar") else { continue }
            let other = windows[id] ?? newWindow(in: id, like: window)
            other.rect = window.rect.offsetBy(dx: arrow.minX - arrowHere.minX, dy: 0)
            other.ownMidX = window.ownMidX.map { $0 + own - ownHere }
            other.dots = true
            other.place()
            guard other.panel.isVisible == false else { continue }
            other.panel.alphaValue = 0   // la montrer là-bas, sans qu'elle passe par ce bureau-ci
            other.panel.orderFrontRegardless()
            Desktops.put(other.panel, in: id)
            other.panel.alphaValue = 1
            log("cache prêt dans un autre bureau, en x \(Int(other.rect.minX))")
        }
    }

    /// La copie de la barre du bureau à l'écran, si on la connaît. Pour quand notre icône est sur un autre écran, et n'en dit rien.
    private func copyOnScreen(in snap: AXNode) -> AXNode? {
        Desktops.on(arrowScreen).flatMap { Desktops.bars.copy(of: $0.current, in: snap, ownPID: ProcessInfo.processInfo.processIdentifier, ownName: "Tidybar") }
    }

    /// Le fond a changé, ou a pu changer. Deux fois, car macOS passe d'un fond d'écran à l'autre en fondu. Le cache vivant suit tout seul.
    private func redrawSoon() {
        guard hasLens == false else { return }
        redraws += 1
        let mine = redraws
        for delay in [0.4, 2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, mine == self.redraws else { return }
                self.nextCapture = .distantPast
                self.tick()
            }
        }
    }

    /// Le fond d'écran se choisit dans les Réglages : en les quittant, refaire le dessin par sécurité.
    @objc private func appLeft(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == "com.apple.systempreferences" { redrawSoon() }
    }

    private func appsChanged(added: [NSRunningApplication], removed: [NSRunningApplication]) {
        guard isEnabled, isWide == false else { return }
        // Une app de plus ne fait pas bouger la flèche tant que notre icône étirée garde tout caché à sa gauche.
        // Son icône arrive parfois longtemps après elle.
        if own.hidesNeighbours == false && added.contains(where: { $0.activationPolicy != .prohibited }) {
            rereadSoon()
            rereadSoon(after: 10)
        }
        if removed.contains(where: { itemPIDs.contains($0.processIdentifier) }) { rereadSoon() }
    }

    /// Écran branché, débranché ou réglé autrement : ses couleurs ont pu changer, et les cartes sont faites pour elles.
    @objc private func screenChanged() {
        MenuBarAX.findNotch()
        lensShape = nil
        backdrop.forgetBars()
        chooseCover(again: true)
        wokeUp()
    }

    /// Le cache d'après les écrans branchés. macOS met notre icône sur tous : elle ne montre rien si l'un d'eux n'a pas d'encoche, car toutes les
    /// icônes y tiennent d'habitude, et Tidybar n'y sert à rien. Sur un Mac qui n'a jamais eu d'encoche, elle reste : c'est la seule façon d'ouvrir la liste.
    private func chooseCover(again: Bool = false) {
        let defaults = UserDefaults.standard, hasNotch = NSScreen.withNotch != nil, isBeside = hasNotch && Self.hasPlainScreen
        if hasNotch { defaults.set(true, forKey: "hasNotch") }
        let wide = isEnabled && isLive && isBeside && bandFails == false, wasWide = isWide
        if wasWide, wide == false { isLeavingBand = true }   // l'étirement de notre icône et la photo de la flèche prennent deux secondes
        own.isShown = isEnabled == false || (hasNotch ? isBeside == false : defaults.bool(forKey: "hasNotch") == false)
        guard wide || wasWide, wide != wasWide || again else { return }
        guard wide else {
            _ = band.start(isLast: true)   // l'écran du Mac a pu changer de place : le cache l'y suit
            showsDots = false
            arrowScreen = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.dropBand() }
            return refreshSoon()
        }
        isLeavingBand = false
        guard band.start() else { return band.stop() }
        guard wasWide == false else { return checkBand() }   // déjà posé
        endSlide()
        slide.hide()
        let covers = [window] + windows.values
        for cover in covers {
            cover.rect = .null
            cover.ownMidX = nil
        }
        windows = [:]
        desktop = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlap) { [weak self] in
            for cover in covers where self?.isWide == true || cover !== self?.window { cover.panel.orderOut(nil) }
        }
        own.mayStretch = false
        showsDots = true
        log("cache large : un écran sans encoche est branché")
        checkBar()
        checkBand()
    }
    private func dropBand() {
        guard isLeavingBand else { return }
        isLeavingBand = false
        band.stop()
    }
    private func dropBandSoon() {
        guard isLeavingBand else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlap) { [weak self] in self?.dropBand() }
    }
    /// Un cache vivant met une ou deux images à paraître. Celui qu'il remplace attend jusque-là, sinon la flèche se voit un instant.
    private static let overlap = 0.05
    private static var hasPlainScreen: Bool { NSScreen.screens.contains { $0.auxiliaryTopLeftArea == nil } }

    /// Lit la barre une fois, pour les bureaux où l'utilisateur n'est pas encore allé, et vérifie à l'écran que le cache efface tout.
    private func checkBand() {
        Task { @MainActor in
            for delay in [0, 0.5, 1.5] {   // les écrans se mettent en place
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                guard self.isWide, let root = MenuBarAX.root() else { return }
                let bar = await MenuBarAX.read(root)
                guard self.isWide, self.paused == false else { continue }
                self.band.learn(from: bar)
                self.onRead(bar)
            }
            guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else { return }
            var failures = 0
            for delay in [0.5, 1, 2, 4, 8, 16] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                guard self.isWide else { return }
                guard self.paused == false, self.barIsChanging == false, let remains = await self.band.check() else { continue }
                self.log("cache large\(remains < 40 ? "" : " raté") : reste \(remains)")
                if remains < 40 { return }
                failures += 1
                guard failures == 3 else { continue }
                self.bandFails = true   // sur cette version de macOS : notre icône s'étire, quitte à laisser un trou sur l'autre écran
                return self.chooseCover()
            }
        }
    }

    /// Le fond a pu changer pendant la veille.
    @objc private func wokeUp() {
        nextCapture = .distantPast
        rereadSoon()
    }

    /// Les menus de l'app au premier plan décident de ce qui déborde. Avec l'encoche, la flèche bouge alors avec notre icône (`follow`).
    /// Sur un écran sans encoche, elle peut apparaître ou disparaître sans que « … » bouge.
    @objc private func frontAppChanged() {
        appChangedAt = Date()
        if isWide { return band.checkApp() }
        guard isEnabled, NSScreen.withNotch == nil else { return }
        rereadSoon(after: 0.4)
    }

    /// Autre bureau, peut-être un autre fond d'écran : refaire le dessin, sans interroger la barre. Le cache vivant y est déjà.
    @objc private func spaceChanged() {
        guard isEnabled else { return }
        if isWide { return band.enterDesktop() }
        enterDesktop()
        guard hasLens == false else { return }
        nextCapture = .distantPast
        tick()
    }

    private func rereadSoon(after delay: Double = 2) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.lastOwnMidX = nil
            self?.tick()
        }
    }

    /// Pendant une ouverture derrière le rideau : ne plus bouger.
    func pause() {
        if paused == false { midXBefore = lastOwnMidX }
        paused = true   // le verre reste, s'il est là : lui seul cache bien une flèche qui vient d'arriver
    }
    private var midXBefore: CGFloat?   // milieu de notre icône à ce moment-là, si le cache était à sa place

    /// Laisse la souris atteindre cette icône, si elle est sous les « … » ou sous le cache large : pour un clic simulé, ou pour demander à macOS ce qu'il
    /// toucherait. Nil : la retenir de nouveau.
    func open(at icon: CGRect?) {
        band.open(at: icon)
        panel.ignoresMouseEvents = icon != nil || barIsChanging
    }
    /// Le rideau vient d'être posé : c'est lui qui retient la souris, sauf sur les « … ». Jusqu'à `resume`.
    func goUnderCurtain() { band.isUnderCurtain = band.isActive }
    /// Où commencent les « … » du cache large, s'il sert.
    var dotsStart: CGFloat? { isWide ? band.dotsStart : nil }

    /// Passe à l'écran des « … », si l'utilisateur se servait de l'autre.
    @MainActor
    func takeOver() async { if isWide { await band.takeOver() } }

    /// La liste s'ouvre : relire où finissent les menus de l'app, au cas où ils auraient changé.
    func listOpens() { band.measureMenus(again: true) }
    /// La barre vient d'être lue, et rien n'y est sorti.
    func learn(from bar: AXNode) { band.learn(from: bar) }

    /// Icônes sorties à la demande de l'utilisateur : ne pas les lui cacher.
    var iconsAreOut: Bool { get { band.stepsAside } set { band.stepsAside = newValue } }

    func resume() {
        catchUp()
        paused = false
        band.isUnderCurtain = false
        open(at: nil)
        lastOwnMidX = nil
        tick()
    }

    /// Pendant la pause, la pastille de macOS a pu arriver ou partir : la flèche a glissé comme notre icône. À faire avant que le rideau se lève.
    private func catchUp() {
        guard paused, isEnabled, isWide == false, isFolded, ownIsReliable, own.hidesNeighbours, own.isChanging == false, lastRect.isNull == false,
              let now = own.midX, let last = midXBefore, case let shift = now - last, (1..<100).contains(abs(shift)) else { return }
        for cover in [window] + windows.values.filter({ $0 !== window }) {
            cover.shift(by: shift)
            cover.place()
        }
        awayMidX = awayMidX.map { $0 + shift }
        log("flèche en x \(Int(lastRect.minX)), derrière le rideau")
    }

    /// Milieu des « … » à l'écran (origine en haut à gauche), pour les essais.
    var center: CGPoint { isWide ? band.center : CGPoint(x: lastRect.midX, y: lastRect.midY) }

    /// Ouvre un menu juste sous la barre.
    func popUp(_ menu: NSMenu) {
        if isWide { return band.popUp(menu) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: view)
    }

    /// À appeler quand la flèche vient de bouger (repliée / dépliée). Deux fois : ce que macOS dit de la barre a parfois plus d'une
    /// seconde de retard.
    func refreshSoon() {
        for delay in [0.4, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.lastOwnMidX = nil
                self?.nextCapture = .distantPast   // la flèche s'est retournée : refaire le dessin
                self?.tick()
            }
        }
    }

    private func start() {
        guard timer == nil else { return }
        chooseCover()
        if isWide == false { enterDesktop() }
        backdrop.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        isLeavingBand = false
        band.stop()
        own.isShown = true
        endSlide()
        slide.hide()
        for window in [window] + windows.values {
            window.panel.orderOut(nil)
            window.rect = .null
            window.ownMidX = nil
        }
        showsDots = false
        own.mayStretch = false
    }

    private func tick() {
        if isWide {
            guard paused == false else { return }
            band.tick()
            checkBar()
            return
        }
        enterDesktop()
        guard paused == false, barIsChanging == false, own.isChanging == false, isSliding == false, isEntering == false else { return }
        if case let idle = MenuBarAX.sinceUse, (69.4..<74).contains(idle) { return expectPillOff(in: max(0, 71 - idle)) }
        guard isEnabled, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
            panel.orderOut(nil)
            return
        }
        // Au cas où un grand écran serait branché : toute petite, notre icône se met juste après la flèche, et le cache large finit avec elle.
        if isElsewhere == false, let isOnDark = own.isOnDark { band.isOnDark = isOnDark }
        if lastRect.isNull == false { band.remember(end: lastRect.maxX + 5, on: arrowScreen) }
        let wallpapers = NSScreen.screens.map { NSWorkspace.shared.desktopImageURL(for: $0) }
        if wallpapers != self.wallpapers {
            if self.wallpapers.isEmpty == false { redrawSoon() }
            self.wallpapers = wallpapers
        }
        // La flèche est collée à « … » : tant que « … » n'a pas bougé, inutile d'interroger la barre.
        // C'est ce qui permet à la pastille d'activité de macOS de disparaître.
        if ownIsReliable, let now = own.midX, let last = lastOwnMidX, abs(now - last) < 1 {
            if lastRect.isNull == false { showOrRefresh(moved: false) }
            return
        }
        reread()
    }

    /// Lit la barre en arrière-plan : une lecture prend une cinquantaine de millisecondes, et un clic peut arriver.
    private func reread() {
        guard reading == false else { return }
        guard let root = MenuBarAX.root() else { panel.orderOut(nil); return }
        reading = true
        barWillBeRead()
        Task { @MainActor in
            let bar = await MenuBarAX.read(root)
            self.reading = false
            if self.paused == false { self.update(with: bar) }
        }
    }
    private var reading = false

    /// Place le cache d'après une lecture récente de la barre.
    func update(with snap: AXNode) {
        guard isEnabled, isWide == false, CGPreflightScreenCaptureAccess() else { return }
        let pids = OverflowModel.itemPIDs(in: snap)
        guard pids.isEmpty == false else { return }   // lecture ratée : ne rien changer
        let screen = OverflowModel.barFrame(in: snap).flatMap { bar in
            NSScreen.screens.first { $0.tidyDisplayID.map { CGDisplayBounds($0).intersects(bar) } == true }
        }
        if screen?.tidyDisplayID != arrowScreen {
            if arrowScreen != nil { leaveDesktops() }
            arrowScreen = screen?.tidyDisplayID
        }
        enterDesktop()
        guard isEntering == false else { return rereadSoon(after: 0.4) }   // cette lecture parle peut-être de l'ancien bureau
        itemPIDs = pids
        own.mayStretch = true
        onRead(snap)
        // Notre icône vient de changer de taille : macOS va déplacer la flèche, inutile de dessiner ici.
        if own.adapt(to: snap) { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        lastOwnMidX = own.midX
        let isElsewhere = isElsewhere
        let here = isElsewhere ? copyOnScreen(in: snap) : lastOwnMidX.flatMap { OverflowModel.onScreen(snap, ownAt: $0, ownPID: pid, ownName: "Tidybar") }
        ownIsReliable = isElsewhere || here != nil
        staleReads = here.map({ OverflowModel.isSettled($0, ownPID: pid, ownName: "Tidybar") }) == true || (isElsewhere && here == nil) ? 0 : staleReads + 1
        if (1...3).contains(staleReads) { rereadSoon(after: 0.7) }
        if isElsewhere, let x = here.flatMap({ OverflowModel.ownGroupFrame(in: $0, ownPID: pid, ownName: "Tidybar")?.midX }) {
            // Ce qu'elle sera quand l'utilisateur reviendra. À un demi-point près : macOS arrondit.
            if window.ownMidX.map({ abs($0 - x) >= 1 }) != false { window.ownMidX = x }
        }
        if ownIsReliable == false && lastRect.isNull == false { return }   // aucune copie à jour : la flèche n'est peut-être pas là où elles le disent
        defer { if let here { placeOthers(in: snap, here: here) } }
        let snap = here ?? snap
        isFolded = OverflowModel.isOwnHidden(in: snap, ownPID: pid, ownName: "Tidybar")
        guard let ip = OverflowModel.indicatorPath(in: snap), let ind = OverflowModel.node(at: ip, in: snap),
              ind.frame.width > 0 else {
            panel.orderOut(nil)   // rien ne déborde : macOS n'affiche pas de flèche
            lastRect = .null
            showsDots = false
            dropBand()
            return
        }
        let dots = isFolded || own.hidesNeighbours || own.isShown == false   // cachée, notre icône ne montre pas les siens
        if dots != window.dots {
            window.dots = dots
            nextCapture = .distantPast   // pour le dessin figé
        }
        let rect = ArrowCoverGeometry.coverRect(indicator: ind.frame, bar: OverflowModel.node(at: Array(ip.prefix(1)), in: snap)?.frame)
        let moved = rect != lastRect
        shape = Shape(arrow: ind.frame.offsetBy(dx: -rect.minX, dy: -rect.minY), size: rect.size,
                      scale: screen?.backingScaleFactor ?? 2, screen: screen?.tidyDisplayID)
        if moved {
            lastRect = rect
            log("flèche en x \(Int(rect.minX))")
            tries = 0
            if hasLens == false { panel.orderOut(nil) }   // pas d'ancien fond d'écran au nouvel endroit
            window.place()
            if hasLens && lensIsRight == false { checkLens() }
        }
        showOrRefresh(moved: moved)
    }

    // MARK: - Cache vivant

    private var hasLens: Bool { isLive && lens != nil && shape != nil && shape == lensShape }

    private func show() {
        guard isEnabled, lastRect.isNull == false, isSliding == false else { return }
        if panel.isVisible == false {
            if isLeavingBand { band.putBehind(panel) } else { slide.putBehind(panel) }
            if let desktop { Desktops.put(panel, in: desktop) }
        }
        showsDots = window.dots
        dropBandSoon()
    }

    /// Cherche les traits de la flèche dans une photo de la barre, et en tire les cartes du cache. Il faut deux photos de suite où elle
    /// est au même endroit : au lancement, ou quand une icône arrive, elle glisse encore un moment vers la place annoncée.
    private func findArrow(_ rect: CGRect, _ shape: Shape) {
        guard #available(macOS 14.0, *), capturing == false else { return }
        capturing = true
        nextCapture = Date().addingTimeInterval(30)   // si la flèche ne s'y voit pas
        Task { @MainActor in
            defer { self.capturing = false }
            // Les cartes sont des nombres : sans le profil exact de l'écran, macOS les convertirait, et viserait à côté.
            let screen = NSScreen.screens.first { $0.tidyDisplayID == shape.screen }
            let space = screen?.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()
            func look() async -> LensPair? {
                guard let photo = await BarCamera.capture(rect, .bar), let bar = BarCamera.pixels(of: photo, in: space) else { return nil }
                return LensPair(bar: bar, scale: CGFloat(photo.width) / rect.width, axis: shape.arrow.midX)
            }
            let first = await look()
            if first != nil { try? await Task.sleep(nanoseconds: 120_000_000) }
            let second = first == nil ? nil : await look()
            guard rect == self.lastRect, shape == self.shape, self.isEnabled, self.barIsChanging == false, self.paused == false else {
                self.nextCapture = .distantPast
                return
            }
            guard let first, let lens = second, lens.dotted.isStill(since: first.dotted) else {
                self.tries += 1
                if self.tries == 6 { self.log("flèche introuvable dans la barre") }
                if self.tries < 6 { self.lookAgainSoon() }
                return
            }
            self.tries = 0
            self.lens = lens
            self.lensSpace = space
            self.lensShape = shape
            self.lensIsRight = false
            self.view.image = nil
            self.view.needsDisplay = true
            for window in [self.window] + self.windows.values { window.show(lens, in: space) }
            self.show()
            self.lastOwnMidX = nil   // relire la barre, pour placer aussi le cache des autres bureaux
            self.checkLens()
        }
    }

    private func lookAgainSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.hasLens == false else { return }
            self.nextCapture = .distantPast
            self.tick()
        }
    }

    /// Vérifie, sur ce que l'utilisateur voit, que la flèche a bien disparu et que les points sont là. Une version de macOS peut
    /// changer ces fonctions sans prévenir : le dessin figé prend alors le relais.
    private func checkLens() {
        guard #available(macOS 14.0, *), let lens = lens?.lens(dots: window.dots) else { return }
        let rect = lastRect, space = CGColorSpaceCreateDeviceRGB()
        Task { @MainActor in
            for delay in [0.15, 0.5, 2, 5] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                guard lens == self.lens?.lens(dots: self.window.dots), rect == self.lastRect else { return }
                guard self.hasLens, self.panel.isVisible, self.barIsChanging == false, self.paused == false,
                      let bar = await BarCamera.capture(rect, .bar), let seen = await BarCamera.capture(rect, .screen),
                      self.barIsChanging == false, self.paused == false,
                      let a = BarCamera.pixels(of: bar, in: space), let b = BarCamera.pixels(of: seen, in: space),
                      let result = lens.result(bar: a, seen: b) else { continue }
                if result.isRight {
                    self.log("cache vivant : \(result)")
                    self.lensIsRight = true
                    self.lensFailures = 0
                    return
                }
                self.log("cache vivant raté : \(result)")
                self.lensFailures += 1
                self.lensShape = nil
                // D'abord recommencer : la barre a pu changer entre-temps.
                guard self.lensFailures == 4 else { return self.lookAgainSoon() }
                self.log("cache vivant sans effet sur cette version de macOS : retour au dessin figé")
                self.isLive = false
                self.lens = nil
                self.leaveDesktops()
                self.window.clearLens()
                self.panel.collectionBehavior = CoverWindow.everywhere
                self.nextCapture = .distantPast
                self.tick()
                return
            }
        }
    }

    // MARK: - Dessin

    private func showOrRefresh(moved: Bool) {
        if isLive {
            if hasLens { show() } else if let shape, moved || Date() > nextCapture { findArrow(lastRect, shape) }
            return
        }
        // Chaque copie du fond fait paraître 3 secondes le point d'enregistrement de macOS, à côté de l'heure. N'en refaire une
        // que si la flèche a bougé, si le cache n'est pas affiché, si le fond a pu changer, ou de temps en temps.
        if moved || panel.isVisible == false || Date() > nextCapture { capture(lastRect) }
    }

    private func capture(_ rect: CGRect) {
        guard #available(macOS 14.0, *), capturing == false else { return }
        capturing = true
        nextCapture = Date().addingTimeInterval(30)   // si cette copie échoue
        Task { @MainActor in
            defer { self.capturing = false }
            guard let wallpaper = await BarCamera.capture(rect, .wallpaper) else { return }
            let bar = await BarCamera.capture(rect, .bar)
            guard rect == self.lastRect, self.isEnabled, self.barIsChanging == false, self.paused == false else {
                self.nextCapture = .distantPast
                return
            }
            // Repeindre seulement les traits ; à défaut, tout le petit morceau de fond d'écran.
            let drawing = bar.flatMap { Self.erase(arrowIn: $0, wallpaper: wallpaper) }
            self.view.image = NSImage(cgImage: drawing?.patch ?? wallpaper, size: rect.size)
            if let ink = drawing?.ink { self.view.ink = ink }   // sinon, garder la couleur précédente
            self.view.dots = self.window.dots
            self.view.needsDisplay = true
            self.panel.orderFrontRegardless()
            self.showsDots = self.window.dots
            self.dropBandSoon()
            // Un fond d'écran dynamique suit l'heure du jour : quelques minutes de retard ne se voient pas.
            if self.nextCapture > .distantPast { self.nextCapture = Date().addingTimeInterval(600) }
        }
    }

    private static func erase(arrowIn bar: CGImage, wallpaper: CGImage) -> (patch: CGImage, ink: NSColor?)? {
        guard let space = wallpaper.colorSpace, space.model == .rgb,
              let a = BarCamera.pixels(of: bar, in: space), let b = BarCamera.pixels(of: wallpaper, in: space),
              let grid = ArrowEraser.patch(bar: a, wallpaper: b), let patch = BarCamera.image(from: grid, in: space) else { return nil }
        guard let found = ArrowEraser.ink(bar: a, wallpaper: b) else { return (patch, nil) }
        let parts: [CGFloat] = [CGFloat(found.r) / 255, CGFloat(found.g) / 255, CGFloat(found.b) / 255, 1]
        return (patch, CGColor(colorSpace: space, components: parts).flatMap { NSColor(cgColor: $0) })
    }
}

/// Les deux caches vivants tirés d'une même photo de la flèche : avec les « … », et sans.
struct LensPair: Equatable {
    let dotted: ArrowLens, bare: ArrowLens
    init?(bar: PixelGrid, scale: CGFloat, axis: CGFloat) {
        guard let dotted = ArrowLens(bar: bar, scale: scale, axis: axis, dots: true),
              let bare = ArrowLens(bar: bar, scale: scale, axis: axis, dots: false) else { return nil }
        (self.dotted, self.bare) = (dotted, bare)
    }
    func lens(dots: Bool) -> ArrowLens { dots ? dotted : bare }
}

/// Une fenêtre du cache, et sa place.
final class CoverWindow {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let view = CoverView(), lensView = LensView()
    var rect = CGRect.null   // à l'écran, origine en haut à gauche
    var ownMidX: CGFloat?    // milieu de notre icône quand cette place était juste
    /// Montrer les « … » à la place de la flèche. Sinon, l'effacer seulement.
    var dots = true { didSet { if dots != oldValue { showLens() } } }
    private var lens: (pair: LensPair, space: CGColorSpace)?

    /// Dessin figé : une seule fenêtre pour tous les bureaux. Mission Control la masque, au cas où son signal manquerait.
    static let everywhere: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    /// Cache vivant : une fenêtre par bureau, qui reste avec la barre pendant que Mission Control l'efface.
    static let oneDesktop: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]

    init() {
        CoverWindow.prepare(panel)
        panel.ignoresMouseEvents = false   // capter les clics même là où la fenêtre est transparente
        view.addSubview(lensView)
        panel.contentView = view
    }

    static func prepare(_ panel: NSPanel) {
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)   // au-dessus de la barre
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = oneDesktop
    }

    /// `space` : couleurs de l'écran.
    func show(_ pair: LensPair, in space: CGColorSpace) {
        lens = (pair, space)
        showLens()
    }

    func clearLens() {
        lens = nil
        lensView.clear()
    }

    private func showLens() {
        if let lens { lensView.show(lens.pair.lens(dots: dots), in: lens.space) }
    }

    func shift(by distance: CGFloat) {
        rect = rect.offsetBy(dx: distance, dy: 0)
        ownMidX = ownMidX.map { $0 + distance }
    }

    func place() {
        guard rect.isNull == false else { return }
        panel.setFrame(ArrowCoverGeometry.cocoaFrame(fromCG: rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0), display: false)
    }
}

final class CoverView: NSView {
    var image: NSImage?
    var dots = false
    var ink = NSColor.labelColor
    var onClick: () -> Void = {}
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.5, alpha: 0.005).setFill()   // invisible, mais garde la zone cliquable
        bounds.fill()
        image?.draw(in: bounds)
        guard dots else { return }
        ink.setFill()
        for circle in Dots.circles(in: bounds) { NSBezierPath(ovalIn: circle).fill() }
    }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#endif
