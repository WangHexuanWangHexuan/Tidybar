#if os(macOS)
import AppKit
import Carbon
import ServiceManagement
import ApplicationServices
import TidybarCore

/// macOS 27 cache lui-même les icônes qui débordent derrière sa flèche (» / «). Tidybar remplace cette
/// flèche par « … » : un clic affiche la liste des apps cachées, et choisir une app ouvre son icône.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var hotKey: HotKey?
    private let defaults = UserDefaults.standard
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private lazy var own = OwnIcon()
    private lazy var cover = ArrowCover(own: own)
    private let journal = Journal(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Tidybar.log"))
    private lazy var opener = AppOpener(cover: cover, own: own, journal: journal)
    private lazy var still = ListStill()
    private weak var openMenu: NSMenu?     // la liste, tant qu'elle est ouverte
    private var choseIcon = false          // une app, ou « montrer les icônes », a été choisie dans la liste
    private var listIsOpen = false
    private var listCount = 0
    private var launchesAtLogin = false    // gardé en mémoire : demander à macOS prend du temps
    /// Vrai : la flèche de macOS est recouverte (invisible), un clic dessus ouvre notre liste.
    private var coverArrow: Bool { defaults.object(forKey: "coverArrow") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        own.log = { [weak self] text in self?.journal.note(text) }
        own.item.button?.target = self
        own.item.button?.action = #selector(statusClicked(_:))
        own.item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        MenuBarAX.setGlobalTimeout()
        MenuBarAX.findNotch()

        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in
            self?.showList(byKeys: true)   // pas `statusClicked` : ⌥ est enfoncée, il sortirait les icônes
        }

        cover.onClick = { [weak self] in self?.statusClicked(nil) }   // nil : pas depuis notre icône
        cover.log = { [weak self] text in self?.journal.note(text) }

        journal.trim()
        journal.note("Tidybar démarre")
        opener.onPictures = { [weak self] in self?.openMenu?.items.forEach { row in self?.setImage(of: row) } }
        DispatchQueue.main.async { [weak self] in self?.launchesAtLogin = SMAppService.mainApp.status == .enabled }
        if AXIsProcessTrusted() {
            startFeatures()
        } else {
            promptAccessibility()
            waitForAccessibility()
        }
    }

    /// Démarre dès que l'Accessibilité est accordée, sans avoir à relancer Tidybar.
    private func waitForAccessibility() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            if AXIsProcessTrusted() { self.startFeatures() } else { self.waitForAccessibility() }
        }
    }

    /// Mode essai : ouvre la vraie liste et y choisit une app, sans toucher la souris, pour mesurer.
    /// Désactivé par défaut (voir NOTES.md).
    @objc private func trial(_ note: Notification) {
        let wanted = note.userInfo?["app"] as? String ?? ""
        let delay = Double(note.userInfo?["delay"] as? String ?? "") ?? 1
        let way = note.userInfo?["way"] as? String ?? ""
        journal.note("essai : \(wanted) \(delay) \(way)")
        switch wanted {
        case "etat": opener.noteBar()
        case "photo": opener.photograph()
        case "icones": opener.toggleIcons()
        case "ferme":   // la liste, revenue après une bascule
            trialClosed = true
            openMenu?.cancelTracking()
        case _ where listIsOpen && way == "souris": if let menu = openMenu { clickRow(of: wanted, in: menu) }
        case "largeur": own.item.length = CGFloat(delay)   // élargit Tidybar : pousse l'icône voisine derrière la flèche
        default:
            trialChoice = listIsOpen ? nil : (wanted, delay, way)
            // Un essai qui n'a pas ouvert la liste ne doit rien choisir dans celle que l'utilisateur ouvrira ensuite.
            after(0.6) { [weak self] in self?.trialChoice = nil }
            switch way {
            case "raccourci": DispatchQueue.main.async { [weak self] in self?.showList(byKeys: true) }   // depuis la file principale : le pire cas
            case "souris": click(at: cover.center)
            default: showList(byKeys: true)
            }
        }
    }
    private var trialChoice: (app: String, delay: Double, way: String)?
    private var runningTrial: (app: String, delay: Double, way: String)?   // celui de la liste ouverte
    private var trialClosed = false                                        // la liste a été fermée par un essai

    /// Choisit l'app de l'essai dans la liste ouverte, comme si sa ligne était survolée jusque-là. Avec « souris »,
    /// par de vrais clics, sur les « … » puis sur la ligne : la seule façon de mesurer tout ce que l'utilisateur attend.
    private func scheduleTrial(in menu: NSMenu) {
        runningTrial = trialChoice
        guard let choice = trialChoice else { return }
        trialChoice = nil
        let number = listCount
        func row() -> NSMenuItem? { self.row(of: choice.app, in: menu) }
        if choice.way == "annule" { after(choice.delay) { [weak self, weak menu] in self?.trialClosed = true; menu?.cancelTracking() } }   // survoler, puis fermer sans choisir
        if choice.way != "souris" { after(0.05) { [weak self] in if let app = row()?.app { self?.opener.anticipate(app) } } }
        if choice.way != "annule" { after(choice.delay) { [weak self] in
            guard let self, self.listIsOpen, self.listCount == number else { return }
            guard let row = row() else {
                self.trialClosed = true
                self.journal.note("essai : « \(choice.app) » n'est pas dans la liste [\(menu.items.filter { $0.tag == Self.appTag }.map { $0.title }.joined(separator: ", "))]")
                menu.cancelTracking()
                return
            }
            if choice.way == "souris" {
                self.clickRow(of: choice.app, in: menu)
            } else {
                self.picked = (row, Date())
                menu.cancelTrackingWithoutAnimation()
            }
        } }
    }

    private func row(of name: String, in menu: NSMenu) -> NSMenuItem? {
        menu.items.first { $0.tag == Self.appTag && $0.title.localizedCaseInsensitiveContains(name) }
    }

    private func clickRow(of name: String, in menu: NSMenu) {
        guard let frame = row(of: name, in: menu)?.accessibilityFrame(), let height = NSScreen.screens.first?.frame.height else { return }
        click(at: CGPoint(x: frame.midX, y: height - frame.midY))
    }

    /// Clic d'essai au rythme d'une main : arriver, enfoncer, relâcher. Le curseur reste là, comme le vrai.
    private func click(at point: CGPoint) {
        func mouse(_ type: CGEventType) {
            let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
            event?.post(tap: .cgSessionEventTap)
        }
        mouse(.mouseMoved)
        after(0.12) { [weak self] in
            mouse(.leftMouseDown)
            self?.after(0.07) { mouse(.leftMouseUp) }
        }
    }

    /// Minuterie qui marche aussi pendant qu'une liste est ouverte.
    private func after(_ delay: Double, _ work: @escaping () -> Void) {
        RunLoop.main.add(Timer(timeInterval: delay, repeats: false) { _ in work() }, forMode: .common)
    }

    private func startFeatures() {
        if defaults.bool(forKey: "trialMode") {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(trial(_:)),
                                                                name: Notification.Name("com.local.tidybar.trial"),
                                                                object: nil, suspensionBehavior: .deliverImmediately)
        }
        // Une autorisation à la fois : l'Enregistrement de l'écran seulement quand l'Accessibilité est là.
        if coverArrow && CGPreflightScreenCaptureAccess() == false { _ = CGRequestScreenCaptureAccess() }
        cover.isEnabled = coverArrow
        opener.start()
        if defaults.bool(forKey: "placedV2") == false && (coverArrow == false || CGPreflightScreenCaptureAccess() == false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.placeNextToArrow(userInitiated: false)
            }
        }
    }

    // MARK: - Clic sur « … »

    @objc private func statusClicked(_ sender: Any?) {
        // Vide, notre icône ne doit pas répondre sur le grand écran.
        guard sender == nil || own.isShown || NSScreen.withNotch?.frame.contains(NSEvent.mouseLocation) == true else { return }
        if AXIsProcessTrusted(), NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            opener.toggleIcons()   // ⌥ clic : sortir ou ranger les icônes, sans passer par la liste
        } else if sender == nil && cover.isElsewhere {
            guard isMoving == false else { return }
            isMoving = true
            Task { @MainActor in
                await self.cover.takeOver()   // sans quoi l'app choisie s'ouvrirait sur l'autre écran
                self.isMoving = false
                self.onArrow = true
                self.showList()
            }
        } else {
            onArrow = sender == nil
            showList()
        }
    }
    private var isMoving = false
    private var onArrow = true   // où la liste s'ouvre : sous la flèche recouverte, ou sous notre icône

    /// Toujours depuis la boucle d'événements. Un menu ouvert depuis la file principale (DispatchQueue.main ou
    /// Task) la bloque jusqu'à sa fermeture : la barre n'était alors préparée qu'après le choix, et l'app
    /// s'ouvrait une seconde plus tard.
    private func showList(byKeys: Bool = false) {
        if byKeys { onArrow = cover.isElsewhere == false }   // sur l'écran dont l'utilisateur se sert
        RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.openList(byKeys: byKeys) }
    }

    /// Affiche tout de suite la dernière liste connue. Pendant qu'elle est ouverte, `opener` la relit et sort
    /// l'icône de l'app survolée si elle en a besoin, pour que l'app choisie s'ouvre sans attendre.
    private func openList(byKeys: Bool) {
        guard listIsOpen == false else { return }
        guard AXIsProcessTrusted() else {
            showMenu(buildMenu(hidden: [], trusted: false))
            return
        }
        listIsOpen = true
        listCount += 1
        let number = listCount
        choseIcon = false
        picked = nil
        trialClosed = false
        journal.note("liste ouverte")
        let shown = opener.hidden, openedAt = Date()
        let menu = buildMenu(hidden: shown, trusted: true)
        menu.delegate = self
        opener.prepare { [weak self, weak menu] now in
            if let self, let menu, now != shown { self.fill(menu, with: now) }
        }
        let watch = watchButton(over: menu)
        scheduleTrial(in: menu)
        openMenu = menu
        showMenu(menu)   // rend la main à la fermeture de la liste
        watch.invalidate()
        listIsOpen = false
        journal.note("liste fermée")
        if let picked {
            openHidden(picked.row)
        } else if byKeys && trialClosed == false && closedItself(since: openedAt) {
            // Le panneau d'une autre app, en se fermant, a refermé la liste ouverte au clavier.
            journal.note("liste fermée toute seule : rouverte")
            trialChoice = runningTrial
            showList()   // une seule fois
            return
        }
        // Le choix au clavier arrive juste après la fermeture. Une liste rouverte entre-temps s'occupe elle-même de la suite.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if let self, self.choseIcon == false, self.listCount == number { self.opener.putAway() }
        }
    }

    /// Vrai si la liste, à peine ouverte au clavier, s'est refermée sans que l'utilisateur ait touché à rien. Ne pas demander à macOS depuis
    /// quand il n'y a pas eu de clic (`secondsSinceLastEventType`) : sa réponse a jusqu'à deux secondes de retard.
    private func closedItself(since start: Date) -> Bool {
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed < 1, clicked == false, hasTapped == false, cover.barIsChanging == false else { return false }
        guard let last = NSApp.currentEvent, last.type == .keyDown || last.type == .keyUp else { return true }
        return last.keyCode == UInt16(kVK_ANSI_B) || now - last.timestamp > elapsed   // le raccourci lui-même, ou une touche d'avant
    }
    private var clicked = false                  // un bouton de la souris a servi depuis l'ouverture de la liste
    private var releasedAt = TimeInterval(0)     // dernier relâchement vu, ou ouverture de la liste
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }   // même horloge que les événements

    /// Un simple toucher du trackpad est parfois si bref que le bouton n'est jamais vu enfoncé. Il en reste l'événement.
    private var hasTapped: Bool {
        let buttons: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        return NSApp.currentEvent.map { buttons.contains($0.type) && $0.timestamp > releasedAt + 0.03 } ?? false
    }

    /// Ligne choisie à la souris, et moment où le bouton a été relâché.
    private var picked: (row: NSMenuItem, at: Date)?
    private var hovered: NSMenuItem?

    /// Ferme la liste dès que le bouton est relâché sur une app. Sans cela, macOS fait d'abord clignoter la ligne
    /// puis s'effacer la liste, et ne donne le choix que 350 ms plus tard.
    private func watchButton(over menu: NSMenu) -> Timer {
        var row: NSMenuItem?     // ligne sous le curseur pendant que le bouton est enfoncé
        var latest: NSMenuItem?  // ligne sous le curseur, la fois d'avant
        var before = NSEvent.pressedMouseButtons, wasDown = before & 1 == 1
        clicked = false
        releasedAt = now
        let timer = Timer(timeInterval: 0.004, repeats: true) { [weak self, weak menu] _ in
            guard let self, let menu, self.picked == nil else { return }
            let buttons = NSEvent.pressedMouseButtons, isDown = buttons & 1 == 1
            let tap = buttons == 0 && before == 0 && self.hasTapped ? NSApp.currentEvent?.type : nil
            let isTap = tap == .leftMouseDown || tap == .leftMouseUp
            if buttons & ~before != 0 || tap != nil { self.clicked = true }
            if before & ~buttons != 0 || tap != nil { self.releasedAt = self.now }
            before = buttons
            let under = menu.highlightedItem ?? (isTap ? latest : nil)
            if isDown || isTap, row !== under {
                row = under
                if let app = row?.app {
                    self.opener.anticipate(app)
                    if self.opener.isSwitch(app) { self.still.prepare() }
                }
            }
            if isDown == false, wasDown || isTap, let chosen = row, let app = chosen.app {
                self.picked = (chosen, Date())
                if self.opener.isSwitch(app) { self.closeUnseen(menu) } else { menu.cancelTrackingWithoutAnimation() }
            }
            wasDown = isDown
            latest = menu.highlightedItem
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Ferme la liste sous sa propre image : après une bascule, comme celle de Caffeine, elle revient à la même place.
    private func closeUnseen(_ menu: NSMenu) {
        Task { @MainActor in
            if await self.still.show() { try? await Task.sleep(nanoseconds: 20_000_000) }   // une image d'écran
            menu.cancelTrackingWithoutAnimation()
        }
    }

    func menuWillOpen(_ menu: NSMenu) { still.handOver() }

    /// Le curseur ne fait souvent que passer sur une ligne : attendre qu'il s'y arrête un peu.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        hovered = item
        guard let item, let app = item.app else { return }
        after(0.05) { [weak self] in
            if let self, self.listIsOpen, self.hovered === item { self.opener.anticipate(app) }
        }
    }

    private func showMenu(_ menu: NSMenu) {
        if onArrow && cover.showsDots {
            if cover.barIsHidden { own.callBar() }   // liste demandée au clavier, en plein écran
            cover.popUp(menu)
            return
        }
        own.item.menu = menu
        own.item.button?.performClick(nil)
        own.item.menu = nil
    }

    /// Met les apps cachées en tête du menu, dans l'ordre reçu. Les lignes déjà là restent : en remplacer une perdrait la sélection.
    /// Si le curseur est déjà sur une ligne, rien ne se décale sous lui : une nouvelle app va à la fin, jusqu'à la prochaine fois.
    private func fill(_ menu: NSMenu, with hidden: [OverflowItem]) {
        func row(of app: OverflowItem) -> NSMenuItem? { menu.items.first { $0.app?.isSameIcon(as: app) == true } }
        for old in menu.items where old.tag == Self.appTag && hidden.contains(where: { old.app?.isSameIcon(as: $0) == true }) == false { menu.removeItem(old) }
        let inUse = menu.highlightedItem != nil
        for (place, app) in hidden.enumerated() {
            let row = row(of: app) ?? newRow(for: app)
            row.title = app.name
            row.representedObject = app
            if row.menu == nil {
                menu.insertItem(row, at: inUse ? menu.items.filter { $0.tag == Self.appTag }.count : place)
            } else if inUse == false && menu.index(of: row) != place {   // son nom a changé
                menu.removeItem(row)
                menu.insertItem(row, at: place)
            }
        }
        if hidden.isEmpty {
            let none = NSMenuItem(title: "Aucune icône cachée", action: nil, keyEquivalent: "")
            none.tag = Self.appTag
            menu.insertItem(none, at: 0)
        }
    }

    private func newRow(for app: OverflowItem) -> NSMenuItem {
        let row = NSMenuItem(title: app.name, action: #selector(openHidden(_:)), keyEquivalent: "")
        row.target = self
        row.tag = Self.appTag
        row.representedObject = app
        setImage(of: row)
        return row
    }

    /// L'icône de l'app. Pour une app qui s'allume et s'éteint, plutôt celle de la barre : la tasse de Caffeine y est pleine ou vide.
    private func setImage(of row: NSMenuItem) {
        guard let app = row.app else { return }
        row.image = opener.picture(for: app)
            ?? NSRunningApplication(processIdentifier: app.pid)?.icon.map { IconGallery.centered($0, NSSize(width: 18, height: 18)) }
    }
    private static let appTag = 1

    private func buildMenu(hidden: [OverflowItem], trusted: Bool) -> NSMenu {
        let menu = NSMenu()
        if trusted == false {
            let ask = NSMenuItem(title: "Autoriser Tidybar (Accessibilité)…",
                                 action: #selector(promptAccessibility), keyEquivalent: "")
            ask.target = self
            menu.addItem(ask)
        } else {
            fill(menu, with: hidden)
        }
        menu.addItem(.separator())
        if hidden.isEmpty == false {
            let show = NSMenuItem(title: "Montrer les icônes cachées dans la barre (⌥ clic)",
                                  action: #selector(showIcons), keyEquivalent: "")
            show.target = self
            menu.addItem(show)
        }
        let settings = NSMenuItem(title: "Réglages", action: nil, keyEquivalent: "")
        settings.submenu = settingsMenu()
        menu.addItem(settings)
        menu.addItem(withTitle: "Quitter Tidybar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    /// À part, pour ne pas les toucher en choisissant une app. La ligne de la flèche dit ce que le clic va faire : avec une
    /// coche, « Remplacer la flèche » la faisait revenir quand on cliquait dessus pour s'en débarrasser.
    private func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
            row.target = self
            menu.addItem(row)
            return row
        }
        _ = add(coverArrow ? "Remettre la flèche de macOS" : "Remplacer la flèche de macOS par « … »", #selector(toggleCover))
        if coverArrow == false { _ = add("Me placer à droite de la flèche de macOS", #selector(menuPlace)) }
        add("Lancer à l'ouverture de session", #selector(toggleLaunchAtLogin)).state = launchesAtLogin ? .on : .off
        return menu
    }

    @objc private func openHidden(_ sender: NSMenuItem) {
        guard let app = sender.app, sender !== lastChosen else { return }
        lastChosen = sender   // macOS peut donner aussi le choix de son côté, un peu plus tard
        let since = picked?.at ?? Date()
        picked = nil
        choseIcon = true
        journal.note("choix : \(sender.title), \(Int(Date().timeIntervalSince(since) * 1000)) ms après le relâchement")
        guard opener.isSwitch(app) else { return opener.open(app, since: since) }
        // Rien ne va s'ouvrir : la liste revient, pour voir l'app s'allumer ou s'éteindre et pouvoir recommencer.
        opener.flip(app, since: since) { [weak self] listMayReturn in
            if listMayReturn { self?.showList() } else { self?.still.hide() }
        }
    }
    private weak var lastChosen: NSMenuItem?

    @objc private func showIcons() {
        choseIcon = true
        opener.toggleIcons()
    }

    func applicationWillTerminate(_ notification: Notification) { opener.quit() }

    // MARK: - Placement à droite de la flèche de macOS

    @objc private func menuPlace() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.placeNextToArrow(userInitiated: true)
        }
    }

    /// Glisse « … » juste à droite de la flèche (⌘-glisser simulé) pour qu'il reste toujours visible.
    private func placeNextToArrow(userInitiated: Bool) {
        guard AXIsProcessTrusted() else { promptAccessibility(); return }
        guard let root = MenuBarAX.root() else { placementFailed(userInitiated); return }
        let before = MenuBarAX.snapshot(root)
        guard let ip = OverflowModel.indicatorPath(in: before), let ind = OverflowModel.node(at: ip, in: before) else {
            defaults.set(true, forKey: "placedV2")   // pas de flèche : rien ne déborde, « … » est visible
            return
        }
        if let own = OverflowModel.ownGroupFrame(in: before, ownPID: ownPID, ownName: "Tidybar"),
           OverflowModel.isRightOfIndicator(own, in: before) {
            defaults.set(true, forKey: "placedV2")
            return
        }
        let wasCollapsed = OverflowModel.isExpanded(ind) == false
        Task { @MainActor in
            // 1) Déplier la flèche pour rendre « … » visible.
            MenuBarAX.setArrows(expanded: true, root: root)
            try? await Task.sleep(nanoseconds: 700_000_000)
            let unfolded = MenuBarAX.snapshot(root)
            guard let own = OverflowModel.ownGroupFrame(in: unfolded, ownPID: self.ownPID, ownName: "Tidybar"),
                  let target = OverflowModel.dropPoint(in: unfolded) else {
                self.placementFailed(userInitiated)
                return
            }
            // 2) ⌘-glisser « … » juste à droite de la flèche.
            await MenuBarMover.commandDrag(from: CGPoint(x: own.midX, y: own.midY), to: target)
            try? await Task.sleep(nanoseconds: 800_000_000)
            let after = MenuBarAX.snapshot(root)
            if let f = OverflowModel.ownGroupFrame(in: after, ownPID: self.ownPID, ownName: "Tidybar"),
               OverflowModel.isRightOfIndicator(f, in: after) {
                self.defaults.set(true, forKey: "placedV2")
            } else {
                self.placementFailed(userInitiated)
            }
            // 3) Replier la flèche si c'est nous qui l'avions dépliée.
            if wasCollapsed && MenuBarAX.setArrows(expanded: false, root: root).isEmpty == false { self.cover.refreshSoon() }
        }
    }

    private func placementFailed(_ userInitiated: Bool) {
        guard userInitiated else { return }
        showInfo("Je n'ai pas pu me déplacer tout seul. Clique sur la flèche » de macOS, puis maintiens ⌘ et glisse « … » juste à droite de la flèche.")
    }

    // MARK: - Divers

    @objc private func toggleCover() {
        let on = coverArrow == false
        defaults.set(on, forKey: "coverArrow")
        cover.isEnabled = on
        if on == false {
            // L'icône normale revient : la remettre du bon côté de la flèche, sinon macOS la cache.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.placeNextToArrow(userInitiated: false)
            }
        }
        if on && CGPreflightScreenCaptureAccess() == false {
            _ = CGRequestScreenCaptureAccess()
            showInfo("Autorise Tidybar dans Enregistrement de l'écran, puis relance-le : la flèche de macOS deviendra « … ».")
        }
    }

    @objc private func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func showInfo(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Tidybar"
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private extension NSMenuItem {
    /// Icône représentée par cette ligne de la liste ; nil pour les autres lignes.
    var app: OverflowItem? { representedObject as? OverflowItem }
}
#endif
