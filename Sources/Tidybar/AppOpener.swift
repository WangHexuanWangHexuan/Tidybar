#if os(macOS)
import AppKit
import ApplicationServices
import TidybarCore

/// Ouvre les apps cachées derrière la flèche de macOS, sans que la barre ni le curseur bougent à l'écran.
///
/// La plupart répondent à un ordre direct, même cachées : leur panneau s'ouvre alors sous les « … ». Météo et
/// PasteNow veulent que leur icône soit sortie. Elle l'est derrière un rideau, une image figée de la barre, dès
/// que leur ligne est survolée dans la liste : au moment du choix, il ne reste qu'à l'ouvrir.
/// Chaque action (liste ouverte, liste fermée, icônes sorties) ouvre une nouvelle session, et tout travail
/// d'une session précédente s'arrête à sa prochaine étape.
final class AppOpener {
    /// Ce que Tidybar a sorti de derrière la flèche.
    private enum Reveal: Int {
        case nothing
        case neighbours   // notre icône s'est faite petite : celles qui tiennent reviennent dans la barre, comme Météo
        case everything   // et la flèche est dépliée
    }

    private let cover: ArrowCover
    private let own: OwnIcon
    private let journal: Journal
    private let curtain = BarCurtain()
    private let gallery = IconGallery()
    private let defaults = UserDefaults.standard
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private var session = 0
    private var reveal = Reveal.nothing
    private var movedAt = Date.distantPast            // début du dernier mouvement
    private var stillAt = Date.distantPast            // fin de son animation : les icônes sont à leur place, à quelques points près
    private var settledAt = Date.distantPast          // et cette fois tout à fait
    private var unfoldedIn = Set<Int>()               // copies de la barre dont Tidybar a déplié la flèche
    private var lastMove: Task<Void, Never>?          // un seul mouvement de la barre à la fois
    private var lastWish: Task<MenuBarAX.Spot?, Never>?      // une seule sortie ou rentrée d'icônes à la fois
    private var wish = 0                              // numéro de la dernière demandée : une plus ancienne s'arrête
    private var askedIn = -1                          // dernière session où une app a eu besoin que la barre change
    private var reading: Task<Void, Never>?           // lecture lancée à l'ouverture de la liste
    private var opening = false                       // une app a été choisie dans cette session
    private var chosenAt = Date()
    private var list: [OverflowItem]?
    private var lastBar: AXNode?                      // dernière lecture, repliée ou non
    private var readAt = Date.distantPast             // quand
    private var isFull = false                        // presque plus de place derrière la flèche à cette lecture
    private var newFromApple: [String: Date] = [:]    // programmes d'Apple vus pour la première fois : à confirmer
    private var counted = Set<String>()               // apps ouvertes la dernière fois que toutes les icônes ont été vues
    private var seen = Set<Int32>()                   // apps dont l'icône était dans la barre à cette lecture, cachée ou non
    private var failures: [String: Int] = [:]         // échecs de suite, par app
    private var unsure = Set<String>()                // apps pour lesquelles tout est à réessayer
    private var clickedOnce = Set<String>()           // apps ouvertes une seule fois par un vrai clic : l'ordre direct a pu tomber mal
    private var suspects: [String: Int] = [:]         // panneaux fermés en même temps que l'icône, par app
    private var crowded = Set<pid_t>()                // apps aux menus si longs qu'aucune icône ne tient à côté de la nôtre
    /// Apps dont le dessin change nettement à chaque bascule, et au bout de combien de temps au plus.
    private var flipDelays = OpenMethod.knownSwitches.mapValues { _ in 0.2 }
    /// Apps dont macOS laisse la place vide dans la barre d'un plein écran, comme Caffeine : impossible d'y photographier leur icône.
    private var undrawn = Set<String>()
    private var wentElsewhere = false                 // l'app choisie a ouvert son panneau sur un autre bureau
    /// Vrai quand les icônes cachées sont visibles dans la barre, sans rideau.
    private(set) var iconsAreOut = false { didSet { cover.iconsAreOut = iconsAreOut } }

    init(cover: ArrowCover, own: OwnIcon, journal: Journal) {
        self.cover = cover
        self.own = own
        self.journal = journal
        for old in ["openMethods", "needsIcon"] { defaults.removeObject(forKey: old) }   // appris par une ancienne version : à refaire
        cover.onRead = { [weak self] snap in self?.remember(snap) }
        // Une icône est sortie sous les « … », et la souris y est retenue : un clic sur eux se perdait, tant que son panneau était ouvert ou que la barre
        // n'était pas encore rangée.
        curtain.onClick = { [weak self] in
            if let self, abs(NSEvent.mouseLocation.x - self.cover.center.x) < 14 { self.cover.onClick() }
        }
    }

    /// Au lancement : replier une flèche restée dépliée, par exemple si Tidybar a été coupée en pleine
    /// ouverture. Sinon la liste resterait vide.
    func start() {
        guard MenuBarAX.root() != nil else { return }   // session qui s'ouvre : la barre n'existe pas encore
        reveal = .everything
        putAway()
    }

    /// En quittant depuis la liste, la barre est parfois dépliée derrière le rideau : la replier avant de partir.
    func quit() {
        session += 1
        guard reveal == .everything, let root = MenuBarAX.root() else { return }
        let arrows = arrowsToFold(in: MenuBarAX.snapshot(root, maxDepth: 3)), done = DispatchSemaphore(value: 0)
        Task.detached { await MenuBarAX.pressArrows(arrows, root: root); done.signal() }
        _ = done.wait(timeout: .now() + 0.5)
    }

    // MARK: - Liste des apps cachées

    /// Dernière liste connue, par ordre alphabétique, sans attendre macOS. Lue sur-le-champ seulement la toute première fois.
    var hidden: [OverflowItem] {
        if list == nil, let root = MenuBarAX.root() { remember(MenuBarAX.snapshot(root, maxDepth: 3)) }
        return OverflowModel.alphabetical((list ?? []).filter { NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false })
    }

    /// `sure` : lecture où toutes les icônes ont eu le temps de revenir. Juste après un mouvement, il en manque souvent.
    private func remember(_ bar: AXNode, sure: Bool? = nil) {
        guard OverflowModel.itemPIDs(in: bar).isEmpty == false else { return }   // lecture ratée
        lastBar = bar
        readAt = Date()
        // La copie du bureau à l'écran : avec de longs menus, une icône de plus est cachée dans l'un, et visible dans l'autre. Celle d'un bureau
        // où l'utilisateur n'est pas retourné garde parfois l'ancien état pendant des heures.
        let here = onScreen(bar) ?? bar
        if reveal == .nothing { cover.learn(from: bar) }
        var now = OverflowModel.hiddenItems(in: here, of: bar, ownPID: ownPID, ownName: "Tidybar", leftOfOwn: cover.hidesNeighbours) {
            NSRunningApplication(processIdentifier: $0)?.localizedName
        }
        // Les apps d'Apple rangées dans la barre portent un nom technique : prendre celui de leur icône.
        for i in now.indices where key(of: now[i].pid)?.hasPrefix("com.apple.") == true {
            now[i].name = OverflowModel.buttonTitle(in: bar, now[i]) ?? now[i].name
        }
        // Une pastille (activité, musique…) passe parfois pour une app, au moment où macOS la pose : ni l'ajouter, ni la garder.
        // Un programme d'Apple n'entre donc dans la liste que s'il est encore là un peu plus tard.
        let pills = OverflowModel.pillOwners(in: bar)
        func isPill(_ item: OverflowItem) -> Bool {
            guard let key = key(of: item.pid) else { return false }
            return key == Self.pillProgram || (pills.contains(key) && now.contains { $0.isSameIcon(as: item) } == false)
        }
        let new = now.filter { item in (list ?? []).contains { $0.isSameIcon(as: item) } == false }.compactMap { key(of: $0.pid) }.filter { $0.hasPrefix("com.apple.") }
        newFromApple = newFromApple.filter { new.contains($0.key) }
        for key in new where newFromApple[key] == nil { newFromApple[key] = Date() }
        now.removeAll { item in
            isPill(item) || key(of: item.pid).flatMap { newFromApple[$0] }.map { Date().timeIntervalSince($0) < 0.4 } == true
        }
        let folded = OverflowModel.isCollapsed(here), ownHidden = OverflowModel.isOwnHidden(in: here, ownPID: ownPID, ownName: "Tidybar")
        isFull = MenuBarAX.notchZones(of: here).first.map { OverflowModel.isNearlyFull(here, ownPID: ownPID, ownName: "Tidybar", notch: $0) } ?? false
        let sure = sure ?? (Date().timeIntervalSince(max(movedAt, own.changedAt)) > 0.7)
        list = OverflowModel.merge(known: (list ?? []).filter { isPill($0) == false }, now: now, complete: sure && folded && ownHidden == false && isFull == false) {
            sure && folded && OverflowModel.isVisible($0, in: here, ownPID: ownPID, ownName: "Tidybar", leftOfOwn: cover.hidesNeighbours)
        }
        if sure && folded && (ownHidden == false || isFull == false) { counted = Self.running }
        // Une icône vient de disparaître, et son app est toujours là : l'utilisateur l'a peut-être glissée tout à gauche, où macOS l'a oubliée. Celle qui
        // vient de se changer en pastille ne compte pas.
        let pids = OverflowModel.itemPIDs(in: here)
        let lost = seen.subtracting(pids).filter { pid in pid != ownPID && (list ?? []).contains { $0.pid == pid } == false }
        if isFull, lost.contains(where: { key(of: $0).map { $0 != Self.pillProgram && pills.contains($0) == false } == true }) { counted = [] }
        seen = pids
    }

    /// Programme de macOS qui affiche la pastille « contournement des protections ». Il n'a pas d'icône à lui.
    private static let pillProgram = "com.apple.accessibility.AXVisualSupportAgent"

    /// Identifiants des apps ouvertes, même sans fenêtre.
    private static var running: Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }) }

    /// Quand la place manque derrière la flèche, macOS oublie les icônes des apps ouvertes ensuite. Se faire petit un
    /// instant, derrière le rideau, les fait toutes revenir.
    @MainActor
    private func recount(_ mine: Int, root: AXUIElement) async {
        guard own.hidesNeighbours, isFull, Self.running.isSubset(of: counted) == false,
              await raiseCurtain(needed: true, while: { mine == self.session }) else { return }
        let start = Date()
        await move(to: .neighbours, mine, root: root)
        var before = 0
        while Date().timeIntervalSince(start) < 1.5 {
            let bar = await MenuBarAX.read(root), here = onScreen(bar) ?? bar, now = OverflowModel.itemPIDs(in: here).count
            guard mine == session, opening == false else { return }   // un choix passe avant : recompter à la prochaine ouverture
            let isBack = OverflowModel.isOwnHidden(in: here, ownPID: ownPID, ownName: "Tidybar") == false
            if isBack && now == before {   // deux lectures d'accord : elles sont toutes revenues
                remember(bar, sure: true)
                journal.note("icônes recomptées en \(milliseconds(since: start)) ms : \(hidden.count)")
                break
            }
            before = isBack ? now : 0
        }
        expireLater(mine)
    }

    /// À appeler juste avant d'ouvrir la liste. `onList` reçoit la liste relue, au cas où elle aurait changé.
    func prepare(onList: @escaping ([OverflowItem]) -> Void) {
        session += 1
        opening = false
        iconsAreOut = false   // si les icônes étaient sorties, elles seront rangées avec le reste
        curtain.open(at: nil)   // passage d'un clic abandonné
        cover.open(at: nil)
        let mine = session
        guard let root = MenuBarAX.root() else { return }
        cover.listOpens()
        if reveal != .nothing || curtain.isUp { expireLater(mine) }   // liste rouverte aussitôt, ou revenue après une bascule : rien n'est encore rangé
        // Après une pause, lire la barre y allume la pastille de macOS, et tout y glisse. Si des icônes vont sortir, photographier la barre avant : le rideau
        // cachera tout cela, et il n'y aura rien à attendre.
        let isRested = MenuBarAX.sinceUse > 60 && cover.isWide == false, strip = self.strip
        let photo = isRested && willTakeOut ? Task.detached(priority: .userInitiated) { await BarCurtain.photograph(strip) } : nil
        if photo != nil { cover.pause() }
        // D'habitude, lire tout de suite : la tâche ne démarre qu'une fois le menu affiché, 30 à 110 ms plus tard. Après une pause, l'attendre : occupée à
        // l'afficher, Tidybar apprendrait trop tard que la flèche part, et ne la cacherait plus.
        let early = isRested ? nil : Task.detached(priority: .userInitiated) { await MenuBarAX.read(root) }
        reading = Task { @MainActor in
            if let photo {
                let image = await photo.value
                guard mine == self.session else { return }
                await self.raiseEarly(image, over: strip, mine)
            }
            guard mine == self.session else { return }
            if self.curtain.isUp == false { self.cover.barWillBeRead() }
            let bar: AXNode
            if let early { bar = await early.value } else { bar = await MenuBarAX.read(root) }
            guard mine == self.session else { return }
            self.remember(bar)
            onList(self.hidden)
            if self.newFromApple.isEmpty == false { self.confirmLater(mine, root: root, onList: onList) }
            await self.recount(mine, root: root)
            if mine == self.session { onList(self.hidden) }
        }
        let read = reading
        Task { @MainActor in
            await read?.value
            self.showcase(mine)
        }
    }

    /// Relit la barre un peu plus tard : un programme d'Apple vu pour la première fois a-t-il vraiment une icône ?
    private func confirmLater(_ mine: Int, root: AXUIElement, onList: @escaping ([OverflowItem]) -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard mine == self.session, self.reveal == .nothing else { return }
            let bar = await MenuBarAX.read(root)
            guard mine == self.session, self.reveal == .nothing else { return }
            self.remember(bar)
            onList(self.hidden)
        }
    }

    // MARK: - Sortir les icônes et les ranger

    /// Bande de la barre où Tidybar agit, sur le bon écran.
    private var strip: CGRect? { lastBar.flatMap { OverflowModel.barFrame(in: $0) } ?? BarCurtain.mainStrip() }

    /// Change ce qui est sorti, sur tous les bureaux. Un mouvement à la fois, et aucun pour une session dépassée :
    /// `reveal` dit ainsi toujours où en est la barre.
    @MainActor
    private func move(to wanted: Reveal, _ mine: Int, root: AXUIElement) async {
        let previous = lastMove
        let task = Task { @MainActor in
            await previous?.value
            guard mine == self.session, self.reveal != wanted else { return }
            let folds = (self.reveal == .everything) != (wanted == .everything)
            self.reveal = wanted
            if wanted == .nothing { self.curtain.open(at: nil) }   // toutes les icônes vont glisser
            self.movedAt = Date()
            // Pour replier, lire la barre avant que notre icône change de taille : c'est elle qui dit si une copie est à jour.
            let toFold = folds && wanted != .everything ? self.arrowsToFold(in: await MenuBarAX.read(root)) : []
            self.own.makesRoom = wanted != .nothing
            defer {
                self.stillAt = Date().addingTimeInterval(0.36)
                // La flèche fait jusqu'à 700 points quand elle se retourne ; sinon, à peu près la largeur de notre icône.
                self.settledAt = Date().addingTimeInterval(BarSpring.settling(folds ? 700 : 250) + 0.03)
            }
            guard folds else { return }
            if wanted == .everything {
                self.unfoldedIn = await MenuBarAX.unfold(knowing: self.lastBar, root: root)
            } else {
                await MenuBarAX.pressArrows(toFold, root: root)
                self.unfoldedIn = []
            }
        }
        lastMove = task
        await task.value
    }

    /// Flèches à presser pour tout replier, d'après une lecture faite pendant que notre icône est petite.
    private func arrowsToFold(in bar: AXNode) -> [[Int]] {
        let upToDate = own.hidesNeighbours ? OverflowModel.windowsUpToDate(in: bar, small: true, ownPID: ownPID, ownName: "Tidybar") : Set(bar.children.indices)
        return OverflowModel.arrowsToFold(in: bar, unfolded: unfoldedIn, upToDate: upToDate)
    }

    /// Façon dont cette app s'ouvre d'habitude. Ordre direct si on ne sait pas encore.
    private func usual(_ item: OverflowItem) -> OpenMethod {
        let key = key(of: item.pid)
        return key.flatMap { switchMethod(for: $0) } ?? method(for: key) ?? .press
    }

    /// Vrai si la liste va sans doute faire sortir des icônes : pour les photographier, ou pour une ligne survolée.
    private var willTakeOut: Bool {
        guard own.hidesNeighbours, cover.isWide == false, isFullScreen == false, reveal == .nothing, curtain.isUp == false else { return false }
        return needsPictures || hidden.contains { usual($0) != .press }
    }

    /// Ligne survolée dans la liste : mettre d'avance la barre comme cette app en a besoin, derrière le rideau.
    func anticipate(_ item: OverflowItem) {
        guard opening == false else { return }
        let mine = session, method = usual(item)
        if method == .press && reveal == .nothing { return }
        Task { @MainActor in _ = await self.go(to: self.level(for: method), item, mine, needsCurtain: true) }
    }

    private func level(for method: OpenMethod) -> Reveal {
        switch method {
        case .press: return .nothing
        case .revealPress: return own.hidesNeighbours ? .neighbours : .everything   // se faire petit suffit à faire revenir Météo
        case .revealClick: return .everything
        }
    }

    /// Met la barre dans cet état et rend l'endroit où toucher l'icône de l'app, une fois qu'elle y est. Nil si elle
    /// n'apparaît pas. Déjà fait grâce à la ligne survolée : quelques millisecondes. `toClick` : laisse ouvert le passage vers l'icône.
    @MainActor
    private func go(to level: Reveal, _ item: OverflowItem, _ mine: Int, needsCurtain: Bool, toClick: Bool = false) async -> MenuBarAX.Spot? {
        wish += 1
        askedIn = mine
        let number = wish, previous = lastWish
        let task = Task { @MainActor () -> MenuBarAX.Spot? in
            _ = await previous?.value
            await self.reading?.value
            func isCurrent() -> Bool { mine == self.session && number == self.wish }
            guard isCurrent(), let root = MenuBarAX.root() else { return nil }
            if level == .nothing {
                await self.putBack(mine, root: root)
                return nil
            }
            if let spot = await self.spotUnderCover(item, toClick: toClick, root: root) { return spot }
            guard isCurrent() else { return nil }
            // Notre icône a beau se faire petite, il n'y a pas toujours la place à côté d'elle : les menus de l'app de devant sont trop longs.
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, tries = level == .neighbours && self.crowded.contains(front) == false
            if tries || level == .everything {
                let spot = await self.bring(level, item, mine, needsCurtain: needsCurtain, toClick: toClick, root: root, while: isCurrent)
                if spot != nil || level == .everything || isCurrent() == false { return spot }
            }
            let spot = await self.bring(.everything, item, mine, needsCurtain: needsCurtain, toClick: toClick, root: root, while: isCurrent)
            if spot != nil { self.crowded.insert(front) }
            return spot
        }
        lastWish = task
        return await task.value
    }

    /// Écran dont l'utilisateur se sert (origine en haut à gauche) : l'app s'ouvre là où est l'icône touchée.
    private var screenInUse: CGRect? { own.screen.map { CGDisplayBounds($0) } }

    /// Sous le cache large, une icône est souvent déjà dans la barre : rien à sortir. Nil si elle est derrière la flèche. Sur un autre écran que celui du
    /// Mac, elles y sont d'habitude toutes, sans cache.
    @MainActor
    private func spotUnderCover(_ item: OverflowItem, toClick: Bool, root: AXUIElement) async -> MenuBarAX.Spot? {
        guard cover.isWide, reveal == .nothing, let lastBar,
              cover.isElsewhere || onScreen(lastBar).flatMap({ OverflowModel.shownFrame(of: item, in: $0) }) != nil,
              let tracked = await MenuBarAX.track(item, in: lastBar, on: screenInUse, ownPID: ownPID, root: root) else { return nil }
        let limit = Date().addingTimeInterval(0.15)
        while Date() < limit {   // l'ouverture dans le cache prend quelques millisecondes
            if let spot = await spot(of: tracked, root: root) {
                if toClick == false { cover.open(at: nil) }
                return spot
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        cover.open(at: nil)
        return nil
    }

    /// La copie du bureau à l'écran, d'après la place de notre icône.
    private func onScreen(_ bar: AXNode) -> AXNode? {
        own.midX.flatMap { OverflowModel.onScreen(bar, ownAt: $0, ownPID: ownPID, ownName: "Tidybar") }
    }

    /// Fige la barre, puis sort les icônes derrière.
    @MainActor
    private func bring(_ level: Reveal, _ item: OverflowItem, _ mine: Int, needsCurtain: Bool, toClick: Bool, root: AXUIElement, while isCurrent: () -> Bool) async -> MenuBarAX.Spot? {
        let start = Date()
        var steps = "", step = start   // durée de chaque étape, pour le journal
        func lap(_ name: String) {
            steps += " \(name) \(milliseconds(since: step))"
            step = Date()
        }
        let moves = reveal != level
        // Si l'utilisateur est sur un autre écran, c'est que l'icône n'y est pas visible : la prendre où elle sort.
        let screen = cover.isElsewhere ? nil : screenInUse
        // Repérer l'icône avant que la barre bouge. Si macOS l'avait oubliée, faute de place, ce sera après.
        var tracked: MenuBarAX.Tracked?
        if let lastBar { tracked = await MenuBarAX.track(item, in: lastBar, on: screen, ownPID: ownPID, root: root) }
        if opening && cover.barIsHidden { own.callBar() }   // en plein écran, macOS la cache peu après la fermeture de la liste
        guard await raiseCurtain(needed: needsCurtain, while: isCurrent) else { return nil }
        var isOut = false
        defer { if (isOut && toClick) == false { curtain.open(at: nil) } }
        lap("rideau")
        await move(to: level, mine, root: root)
        lap("mouvement")
        for attempt in level == .neighbours ? 3...3 : 1...3 {
            let limit = Date().addingTimeInterval(0.3)
            while Date() < limit {
                guard isCurrent() else { return nil }
                if tracked == nil { tracked = await MenuBarAX.track(item, in: await MenuBarAX.read(root), on: screen, ownPID: ownPID, root: root) }
                if let spot = await spot(of: tracked, root: root) {
                    isOut = true
                    lap("attente")
                    if moves {
                        journal.note("icône sortie en \(milliseconds(since: start)) ms :\(steps)")
                        expireLater(mine)
                        if level == .everything && opening == false && needsPictures { Task { @MainActor in await self.shootIcons(mine) } }
                    }
                    return spot
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            guard isCurrent(), attempt < 3 else { break }
            if opening && cover.barIsHidden { own.callBar() }   // cachée entre-temps
            let bar = await MenuBarAX.read(root)
            guard isCurrent() else { return nil }
            tracked = await MenuBarAX.track(item, in: bar, on: screen, ownPID: ownPID, root: root)   // la repérer de nouveau : la barre a pu changer
            var missed = Set<Int>()
            if level == .everything {
                missed = Set(OverflowModel.arrowsToPress(in: bar, toExpand: true).map { $0[0] })   // un appui s'est perdu
                if own.hidesNeighbours { missed.formIntersection(OverflowModel.windowsUpToDate(in: bar, small: true, ownPID: ownPID, ownName: "Tidybar")) }
            }
            // La flèche est dépliée, et l'icône annoncée : elle glisse encore. Tout à gauche, elle n'arrive parfois qu'après 600 ms.
            if missed.isEmpty, tracked != nil, attempt == 1 { continue }
            var there = "elle n'est plus dans la barre"
            if let old = tracked, case let copies = await MenuBarAX.frames(of: old), let f = copies.first?.icon {
                there = copies.map { "en x \(Int($0.icon.minX)), nous \(Int($0.own ?? 0))" }.joined(separator: " ou ") + ", "
                    + (await MenuBarAX.whatIs(at: CGPoint(x: f.midX, y: f.midY), root: root))
            }
            journal.note("icône pas sortie : \(there) ; \(OverflowModel.summary(of: bar).first ?? "")")
            guard missed.isEmpty == false else { continue }
            await MenuBarAX.pressArrows(OverflowModel.arrows(in: bar, windows: missed), root: root)
            unfoldedIn.formUnion(missed)
            stillAt = Date().addingTimeInterval(0.36)   // en retard : les icônes glisseront encore quand macOS les annoncera
        }
        return nil
    }

    /// Où toucher cette icône, si elle est sortie. Le rideau s'ouvre à cet endroit, le temps de vérifier.
    @MainActor
    private func spot(of tracked: MenuBarAX.Tracked?, root: AXUIElement) async -> MenuBarAX.Spot? {
        guard let tracked else { return nil }
        for place in await MenuBarAX.places(of: tracked, waitForOwn: own.hidesNeighbours) {
            if curtain.isUp { curtain.open(at: place) } else if cover.isWide { cover.open(at: place) }
            if let spot = await MenuBarAX.spot(at: place, of: tracked.pid, root: root) { return spot }
        }
        return nil
    }

    /// Pose le rideau s'il n'y est pas. Faux s'il est indispensable et impossible, ou si la demande est dépassée.
    @MainActor
    private func raiseCurtain(needed: Bool, while isCurrent: () -> Bool) async -> Bool {
        guard curtain.coversAll == false else { return isCurrent() }
        await own.untilBarIsBack()
        while curtain.isFading { try? await Task.sleep(nanoseconds: 10_000_000) }   // il serait sur la photo
        await untilNothingSlides(while: isCurrent)
        guard isCurrent() else { return false }
        cover.pause()
        let strip = self.strip
        var image = await BarCurtain.photograph(strip)
        // La barre vient de bouger : la photo n'est bonne que si la suivante est pareille. La flèche y resterait sinon à moitié effacée.
        let limit = Date().addingTimeInterval(0.6)
        while own.wasMoving, cover.isWide == false, Date() < limit, isCurrent(), let strip, let first = image {
            image = await BarCurtain.photograph(strip)
            let dots = cover.center.x - strip.minX
            if let image, BarCamera.areAlike(first, image, in: max(0, dots - 75)...min(strip.width, dots + 25), width: strip.width) { break }
        }
        guard isCurrent() else { return false }
        guard let image, let strip else {
            if needed { cover.resume() }   // ne rien sortir sous les yeux de l'utilisateur
            return needed == false
        }
        await lay(image, over: strip, isOld: false)
        return isCurrent()
    }

    /// Pose le rideau avec une photo faite avant que rien ne bouge.
    @MainActor
    private func raiseEarly(_ image: CGImage?, over strip: CGRect?, _ mine: Int) async {
        guard let image, let strip else { return cover.resume() }
        await lay(image, over: strip, isOld: true)
        if mine == session { expireLater(mine) }
    }

    @MainActor
    private func lay(_ image: CGImage, over strip: CGRect, isOld: Bool) async {
        curtain.show(image, over: strip, icons: lastBar.flatMap { iconsZone(in: onScreen($0) ?? $0) }, isOld: isOld)
        cover.goUnderCurtain()
        // Une image d'écran : le rideau doit être posé avant que rien ne bouge, 30 ms plus tard au plus tôt.
        try? await Task.sleep(nanoseconds: 17_000_000)
    }

    /// Après une pause, lire la barre allume la pastille de macOS, et tout glisse. Photographiée à ce moment-là, la barre resterait ainsi sous les yeux
    /// de l'utilisateur, la flèche à moitié effacée, tant que la liste est ouverte : attendre qu'elle ne bouge plus.
    @MainActor
    private func untilNothingSlides(while isCurrent: () -> Bool) async {
        while isCurrent() {
            let woke = MenuBarAX.wokeAt   // la pastille était peut-être déjà là : rien ne glissera
            let end = own.slidAt > woke ? own.slidAt.addingTimeInterval(SlideCover.duration) : woke.addingTimeInterval(0.25)
            guard case let rest = end.timeIntervalSinceNow, rest > 0 else { break }
            try? await Task.sleep(nanoseconds: UInt64(min(rest, 0.02) * 1e9))
        }
        guard isCurrent(), own.slidAt > readAt, let root = MenuBarAX.root() else { return }
        let bar = await MenuBarAX.read(root)   // les places lues avant ne sont plus bonnes
        if OverflowModel.itemPIDs(in: bar).isEmpty == false { (lastBar, readAt) = (bar, Date()) }
    }

    /// Une liste laissée ouverte longtemps ne doit pas figer la barre : ranger après 20 s.
    private func expireLater(_ mine: Int) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard mine == self.session, self.opening == false else { return }
            await self.tidy(mine)
        }
    }

    /// Range tout, puis lève le rideau une fois l'animation de macOS vraiment finie. Trop tôt, on verrait la flèche dépasser son cache.
    @MainActor
    private func tidy(_ mine: Int) async {
        guard mine == session else { return }
        if reveal != .nothing, let root = MenuBarAX.root() {
            await move(to: .nothing, mine, root: root)
            if curtain.isUp == false { cover.refreshSoon() }   // la flèche se retourne sous les yeux de l'utilisateur
        }
        await untilStill(folding: true)
        if curtain.isUp { await untilNothingSlides(while: { mine == self.session }) }
        guard mine == session else { return }
        cover.resume()
        curtain.hide()
        if let lastBar { _ = own.adapt(to: lastBar) }   // des icônes sont peut-être arrivées ou parties
        checkLater()
    }

    /// L'arbre de macOS annonce l'état final tout de suite, mais les icônes glissent encore un moment. En plein écran, la flèche se retourne plus
    /// tard : jusqu'à 780 ms, et son cache la brouillerait. Si macOS y cache la barre entre-temps, il n'y a plus rien à attendre.
    private func untilStill(folding: Bool = false) async {
        while true {
            let isSlow = folding && isFullScreen && cover.barIsHidden == false
            let rest = (folding ? max(settledAt, stillAt.addingTimeInterval(isSlow ? 0.45 : 0)) : stillAt).timeIntervalSinceNow
            guard rest > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(min(rest, 0.05) * 1e9))
        }
    }

    /// Vérifie qu'aucune flèche n'est restée dépliée, même sur un autre bureau. La copie d'un autre bureau peut être en
    /// retard : la presser à tort la déplierait, donc attendre qu'elle soit à jour.
    private func checkLater(tries: Int = 4) {
        let move = movedAt
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard move == self.movedAt, self.reveal == .nothing, let root = MenuBarAX.root() else { return }
            let bar = await MenuBarAX.read(root)
            guard move == self.movedAt else { return }
            let open = Set(OverflowModel.arrowsToPress(in: bar, toExpand: false).map { $0[0] })
            guard open.isEmpty == false else { return }
            let sure = self.own.hidesNeighbours ? open.intersection(OverflowModel.windowsUpToDate(in: bar, small: false, ownPID: self.ownPID, ownName: "Tidybar")) : open
            self.journal.note("flèche annoncée dépliée dans \(open.sorted()), sûr dans \(sure.sorted())")
            await MenuBarAX.pressArrows(OverflowModel.arrows(in: bar, windows: sure), root: root)
            if sure.isEmpty == false { self.cover.refreshSoon() }
            if tries > 1 { self.checkLater(tries: tries - 1) }
        }
    }

    // MARK: - Ouvrir une app

    /// `since` : moment où l'utilisateur a relâché le bouton. Les durées du journal partent de là.
    func open(_ item: OverflowItem, since: Date) {
        opening = true
        chosenAt = since
        let mine = session
        Task { @MainActor in await self.run(mine, item) }
    }

    @MainActor
    private func run(_ mine: Int, _ item: OverflowItem) async {
        guard let root = MenuBarAX.root() else { NSSound.beep(); return }
        let key = key(of: item.pid) ?? item.name
        let learned = method(for: key)
        let target = target(item, key, learned)
        var opened = false, isOut = false
        wentElsewhere = false
        for method in OpenMethod.attempts(learned: learned) {
            guard mine == session else { return }
            isOut = method != .press
            switch method {
            case .press:
                _ = await go(to: .nothing, item, mine, needsCurtain: false)
                isOut = lastBar.map { OverflowModel.iconPath(in: $0, item) == nil } ?? false
                if isOut == false {
                    opened = await press(target, at: nil, root: root)
                    isOut = wasRefused   // la barre a été lue quand les icônes étaient sorties, et macOS vient d'oublier celle-ci en les rangeant
                }
                if isOut {
                    guard await recallIcons(mine, root: root) else { return }
                    opened = await press(target, at: nil, root: root)
                }
            case .revealPress:
                let spot = await go(to: level(for: method), item, mine, needsCurtain: false)
                opened = await press(target, at: spot, root: root)
            case .revealClick:
                opened = await click(target, mine, known: learned == method, root: root)
            }
            if cover.isWide && reveal == .nothing { isOut = false }   // son icône était déjà dans la barre
            note(target, method, opened)
            if opened {
                let byLuck = method == .revealClick && learned == nil && clickedOnce.insert(key).inserted
                // En plein écran, ce qui marche d'habitude échoue parfois, tant que la barre est cachée : ne pas l'oublier pour autant.
                if switches[key] == nil && byLuck == false && (learned == nil || isFullScreen == false) { learn(method, for: key) }
                break
            }
            if target.wasFront && learned == method { break }   // déjà devant : elle n'avait rien de plus à montrer
        }
        // Déjà au premier plan : elle n'avait rien de plus à montrer, ce n'est pas un échec.
        if opened == false && target.wasFront { opened = true }
        if wentElsewhere || (opened == false && learned == nil) { NSSound.beep() }
        settle(key, opened: opened)
        guard mine == session else { return }
        if opened && isOut == false {
            await tidy(mine)   // rien n'est sorti, sauf si une autre ligne avait été survolée
        } else {
            await finish(mine, target, opened: opened, root: root)
        }
    }

    /// Avant un ordre direct : si des icônes sont sorties, les ranger d'abord, sinon le panneau s'ouvrirait
    /// loin des « … ». Pas besoin d'attendre la fin de l'animation.
    @MainActor
    private func putBack(_ mine: Int, root: AXUIElement) async {
        guard reveal != .nothing else { return }
        await move(to: .nothing, mine, root: root)
        try? await Task.sleep(nanoseconds: 80_000_000)
    }

    private struct Target {
        let item: OverflowItem, key: String
        let learned: OpenMethod?   // façon qui a marché les autres fois
        var pid: Int32 { item.pid }
        var name: String { item.name }
        let before: (all: Set<Int>, popups: Set<Int>)
        let anywhere: Set<Int>?   // en plein écran : ses panneaux déjà ouverts, tous bureaux compris
        let wasFront: Bool
    }

    private func target(_ item: OverflowItem, _ key: String, _ learned: OpenMethod?) -> Target {
        Target(item: item, key: key, learned: learned, before: MenuBarAX.windows(of: item.pid),
               anywhere: isFullScreen ? MenuBarAX.popupsAnywhere(of: item.pid) : nil, wasFront: isFrontmost(item.pid))
    }

    private func note(_ target: Target, _ method: OpenMethod, _ opened: Bool) {
        let result = opened ? "ouverte \(wentElsewhere ? "sur un autre bureau " : "")en \(Int(signAt.timeIntervalSince(chosenAt) * 1000)) ms" : "sans réaction après \(milliseconds(since: chosenAt)) ms"
        journal.note("\(target.name) : \(method.rawValue), \(result)")
    }

    /// Range les icônes derrière le rideau. Si le panneau de l'app se ferme avec son icône, le rouvre et
    /// laisse les icônes sorties jusqu'à ce qu'il soit fermé.
    @MainActor
    private func finish(_ mine: Int, _ target: Target, opened: Bool, root: AXUIElement) async {
        func popups() -> Set<Int> { MenuBarAX.windows(of: target.pid).popups.subtracting(target.before.popups) }
        if opened && needsIcon(target.key) == false {
            let clicks = ClickWatch()
            try? await Task.sleep(nanoseconds: 250_000_000)
            let shown = popups()   // relevé juste avant de ranger : un panneau déjà fermé l'a été par l'utilisateur
            let tidying = Task { @MainActor in await self.tidy(mine) }
            // Un panneau qui a besoin de son icône se ferme dès qu'elle est rangée. Fermé plus tard, il l'est par l'utilisateur ou par l'app elle-même.
            try? await Task.sleep(nanoseconds: isFullScreen ? 950_000_000 : 500_000_000)
            let isClosed = shown.isEmpty == false && shown.isDisjoint(with: popups()) && clicks.seen == false
            await tidying.value
            guard mine == session, isClosed else { return }
            journal.note("\(target.name) : a besoin de son icône")
            suspects[target.key, default: 0] += 1
            // Une seule fois peut être un hasard : écran branché, app occupée…
            if suspects[target.key] == 2 { rememberNeedsIcon(target.key) }
            _ = await click(target, mine, known: true, root: root)
        }
        guard mine == session else { return }
        // Le panneau a besoin de son icône, mais pas l'utilisateur : la garder cachée, et rendre le reste de la barre.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if opened == false { await move(to: .everything, mine, root: root) }
        let bar = opened ? await MenuBarAX.read(root) : nil, here = bar.flatMap { onScreen($0) } ?? bar
        guard mine == session else { return }
        if let here, let zone = zoneToHide(in: here) {
            curtain.narrow(to: zone, firstIcon: firstIcon(in: here) ?? zone.lowerBound)
        } else {
            curtain.hide()
        }
        if curtain.isUp == false {
            iconsAreOut = reveal != .nothing
            cover.resume()
            cover.refreshSoon()
        }
        if opened == false {
            // Rien n'a marché : laisser les icônes visibles 10 s, pour un clic à la main.
            await photographBar()
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        let waiting = popups()
        for _ in 0..<2400 {   // 10 min au plus
            guard mine == session else { return }
            if waiting.isDisjoint(with: MenuBarAX.windows(of: target.pid).popups) { break }
            if curtain.isUp {
                curtain.stay()
                if reveal == .everything, NSWorkspace.shared.frontmostApplication?.processIdentifier != front {
                    // Autre app au premier plan : ses menus, à gauche, ne sont plus ceux du rideau.
                    curtain.hide()
                    iconsAreOut = true
                    cover.resume()
                }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if mine == session { putAway() }
    }

    /// Partie de la barre où des icônes sont sorties : de l'encoche à notre icône ou, si les menus de l'app sont longs, à la flèche. Dépliée, elle en
    /// met aussi à gauche de l'encoche, à la place des derniers menus. Nil sans encoche.
    private func zoneToHide(in bar: AXNode) -> ClosedRange<CGFloat>? {
        guard let notch = MenuBarAX.notchZones(of: bar).first, let frame = OverflowModel.barFrame(in: bar),
              let ours = OverflowModel.ownGroupFrame(in: bar, ownPID: ownPID, ownName: "Tidybar") else { return nil }
        let start = reveal == .everything ? frame.minX : notch.upperBound
        let end = max(ours.maxX, reveal == .everything ? OverflowModel.arrowFrame(in: bar)?.maxX ?? 0 : 0)
        return start < end ? start...end : nil
    }

    /// Place de chaque icône cachée dans cette lecture.
    private func iconFrames(in bar: AXNode) -> [CGRect] {
        hidden.compactMap { item in OverflowModel.iconPath(in: bar, item).flatMap { OverflowModel.node(at: Array($0.prefix(2)), in: bar)?.frame } }
    }

    /// Bord gauche de la première icône sortie.
    private func firstIcon(in bar: AXNode) -> CGFloat? { iconFrames(in: bar).map { $0.minX }.min() }

    /// Là où des icônes peuvent sortir, au plus loin : elles se rangent à gauche des « … », en sautant l'encoche, et la nôtre met
    /// un moment à rétrécir. `bar` : lecture faite avant.
    private func iconsZone(in bar: AXNode) -> ClosedRange<CGFloat>? {
        guard let arrow = cover.dotsStart ?? OverflowModel.arrowFrame(in: bar)?.minX, let strip = OverflowModel.barFrame(in: bar) else { return nil }
        let ours = OverflowModel.ownGroupFrame(in: bar, ownPID: ownPID, ownName: "Tidybar")?.width ?? 0
        let widths = iconFrames(in: bar).reduce(ours) { $0 + $1.width }
        let start = max(strip.minX, (MenuBarAX.notchZones(of: bar).first?.lowerBound ?? arrow) - widths)
        return start < arrow ? start...arrow : nil
    }

    /// Dit si l'utilisateur a cliqué, ou appuyé sur une touche, dans une autre app depuis sa création : il a sans doute fermé lui-même le panneau. Les compteurs de
    /// macOS (`secondsSinceLastEventType`) le diraient jusqu'à deux secondes trop tard.
    private final class ClickWatch {
        private(set) var seen = false
        private var monitor: Any?
        init() {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] _ in self?.seen = true }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    /// Presse l'icône par l'Accessibilité, sans toucher au curseur.
    @MainActor
    private func press(_ target: Target, at spot: MenuBarAX.Spot?, root: AXUIElement) async -> Bool {
        // Guetter la réaction sans attendre la réponse de l'app : elle ne vient parfois qu'à la fermeture de son menu.
        let reply = Reply(), bar = lastBar
        Task { @MainActor in
            reply.answer = await MenuBarAX.pressIcon(target.item, at: spot, in: bar, root: root)
            reply.at = Date()
        }
        let opened = await reacted(target, after: reply)
        wasRefused = opened == false && reply.answer == .refused
        return opened
    }
    private var wasRefused = false   // au dernier ordre direct, l'icône était introuvable

    /// Fait revenir les icônes que macOS a oubliées, faute de place : elles reviennent, toujours cachées, dès que la nôtre rétrécit. Faux si l'utilisateur est
    /// passé à autre chose.
    @MainActor
    private func recallIcons(_ mine: Int, root: AXUIElement) async -> Bool {
        guard mine == session, await raiseCurtain(needed: false, while: { mine == self.session }) else { return false }
        await move(to: .neighbours, mine, root: root)
        try? await Task.sleep(nanoseconds: 80_000_000)
        return mine == session
    }

    private final class Reply { var answer: MenuBarAX.Answer?, at = Date() }

    /// Vrai clic sur l'icône sortie, curseur caché. `known` : l'app répond d'habitude, un clic sans effet s'est donc
    /// perdu et on recommence. Sinon, un seul clic : elle a peut-être fait quelque chose sans rien montrer.
    @MainActor
    private func click(_ target: Target, _ mine: Int, known: Bool, root: AXUIElement) async -> Bool {
        for attempt in 1...(known && target.wasFront == false ? 2 : 1) {
            guard let spot = await go(to: .everything, target.item, mine, needsCurtain: false, toClick: true), mine == session else {
                journal.note("\(target.name) : icône introuvable")
                return false
            }
            var looks: Data?
            // Une app qui a déjà ouvert quelque chose n'est pas un interrupteur. En plein écran, la barre va et vient : deux photos y diffèrent toujours.
            if known == false, target.learned == nil, isFullScreen == false {
                // Avant la fin de l'animation, l'icône n'est pas encore dessinée à sa place.
                await untilStill()
                looks = await look(of: spot)
                guard mine == session else { return false }
            }
            let popups = MenuBarAX.systemPopups()
            guard await click(at: spot, of: target.pid, root: root) else { continue }
            let opened = await reacted(target)
            cover.open(at: nil)
            if opened { return true }
            let pill = MenuBarAX.systemPopups().isSubset(of: popups) == false
            journal.note("\(target.name) : clic \(attempt) sans réaction, x \(Int(spot.point.x)), pastille ouverte \(pill)")
            if pill {
                // La pastille de macOS recouvrait l'icône : refermer sa fenêtre et s'arrêter là.
                await click(at: spot, of: nil, root: root)
                try? await Task.sleep(nanoseconds: 50_000_000)
                cover.open(at: nil)
                return false
            }
            if let looks, await provesSwitch(target, spot, looks, root: root) { return true }
        }
        return false
    }

    /// Clic simulé jusqu'à la vraie barre, à travers les « … » et le rideau. Refermer ensuite avec `cover.open(at: nil)`.
    /// `pid` : l'app à toucher. macOS met parfois plus de 20 ms à ouvrir le passage, et le clic se perdrait dans le rideau : attendre d'y voir
    /// l'icône. Faux si elle n'y est plus : rien n'a été cliqué.
    @MainActor
    @discardableResult
    private func click(at spot: MenuBarAX.Spot, of pid: Int32?, root: AXUIElement) async -> Bool {
        cover.open(at: spot.frame)
        curtain.open(at: spot.frame)
        defer { curtain.open(at: nil) }   // celui du cache attend que l'app ait réagi
        var point = spot.point
        if let pid {
            let limit = Date().addingTimeInterval(0.3)
            var seen = await MenuBarAX.spot(at: spot.frame, of: pid, root: root)
            while seen == nil, Date() < limit {
                try? await Task.sleep(nanoseconds: 5_000_000)
                seen = await MenuBarAX.spot(at: spot.frame, of: pid, root: root)
            }
            guard let seen else {
                cover.open(at: nil)
                return false
            }
            point = seen.point
        }
        await MenuBarMover.click(at: point)
        return true
    }

    // MARK: - Icônes qui n'ouvrent rien

    /// Vrai pour une app qu'un choix allume ou éteint, sans rien ouvrir : la liste peut alors rester à l'écran.
    func isSwitch(_ item: OverflowItem) -> Bool { key(of: item.pid).flatMap { switchMethod(for: $0) } != nil }

    /// Bascule une telle app. `done` est appelé quand la liste peut revenir, avec faux si l'app a ouvert quelque chose cette
    /// fois : la liste passerait devant. Le nouveau dessin de l'icône arrive un peu après, par `onPictures`.
    func flip(_ item: OverflowItem, since: Date, done: @escaping (Bool) -> Void) {
        opening = true
        chosenAt = since
        let mine = session
        Task { @MainActor in
            guard let root = MenuBarAX.root(), let key = self.key(of: item.pid), let method = self.switchMethod(for: key) else { NSSound.beep(); return done(true) }
            let target = self.target(item, key, nil)
            let sent = await self.toggle(target, by: method, mine, root: root)
            self.journal.note("\(item.name) : \(method.rawValue), \(sent ? "basculée en" : "icône introuvable après") \(self.milliseconds(since: since)) ms")
            guard sent else { NSSound.beep(); return done(true) }
            self.cover.open(at: nil)
            if self.hasOpened(target) {
                self.isNoSwitch(key, method)
                done(false)
                guard mine == self.session else { return }
                return method == .press ? await self.tidy(mine) : await self.finish(mine, target, opened: true, root: root)
            }
            done(true)
            // Un menu plus lent à venir : la prochaine fois, elle s'ouvrira comme les autres.
            if await self.reacted(target) { self.isNoSwitch(key, method) }
        }
    }

    private func isNoSwitch(_ key: String, _ method: OpenMethod) {
        switches[key] = nil
        learn(method, for: key)
    }

    /// L'action qui bascule cette app une seule fois ; nil si elle ouvre quelque chose. Ce que Tidybar a vu passe avant ce qu'on
    /// croyait savoir d'elle.
    private func switchMethod(for key: String) -> OpenMethod? {
        switches[key] ?? (defaults.dictionary(forKey: Self.methodsKey)?[key] == nil ? OpenMethod.knownSwitches[key] : nil)
    }

    /// Certaines apps, comme Caffeine, s'allument ou s'éteignent d'un clic sans rien ouvrir : seul le dessin de leur icône
    /// change. L'ordre direct, puis le clic, viennent peut-être de les basculer deux fois. Un ordre de plus dit s'il compte :
    /// s'il change le dessin, il y a eu trois bascules, sinon une seule. Dans les deux cas, l'app finit comme voulu.
    @MainActor
    private func provesSwitch(_ target: Target, _ spot: MenuBarAX.Spot, _ before: Data, root: AXUIElement) async -> Bool {
        guard let after = await stillLook(of: spot), Self.differ(after, before) else { return false }
        _ = await MenuBarAX.pressIcon(target.item, at: nil, in: lastBar, root: root)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let answersOrders = await stillLook(of: spot).map { Self.differ($0, after) } ?? false
        journal.note("\(target.name) : s'allume et s'éteint, \(answersOrders ? "sur ordre direct" : "par un vrai clic")")
        switches[target.key] = answersOrders ? .press : .revealClick
        signAt = Date()
        return true
    }

    /// L'ordre direct donné à un interrupteur : son app, et son dessin d'avant.
    private var ordered: (key: String, picture: String, before: Glyph)?
    /// Cet ordre n'a rien changé au dessin : Tidybar s'était trompée, cette app veut un vrai clic. Sans cela, elle ne basculerait plus jamais.
    private func checkOrder() {
        guard let (key, picture, before) = ordered, gallery.isStale(picture, after: 5) == false, let now = gallery.glyph(for: picture) else { return }
        ordered = nil
        guard now.hasFlipped(from: before) == false else { return }
        journal.note("\(key) : l'ordre direct ne la bascule pas, un vrai clic la prochaine fois")
        switches[key] = .revealClick
    }

    /// Le dessin, une fois qu'il ne change plus : une icône pressée reste allumée un instant, et une icône qui arrive finit de se placer.
    private func stillLook(of spot: MenuBarAX.Spot) async -> Data? {
        var last = await look(of: spot)
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let now = await look(of: spot)
            if let now, let last, Self.differ(now, last) == false { return now }
            last = now
        }
        return last
    }

    /// Vrai si plus d'un centième du dessin a nettement changé : le fond d'écran, derrière, varie parfois un peu.
    private static func differ(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, a.isEmpty == false else { return true }
        return zip(a, b).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 40 ? 1 : 0) } * 100 > a.count
    }

    /// Dessin de l'icône, derrière le rideau. Nil sans l'Enregistrement de l'écran.
    @MainActor
    private func look(of spot: MenuBarAX.Spot) async -> Data? {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else { return nil }
        return await BarCamera.capture(spot.frame, .bar).flatMap { $0.dataProvider?.data as Data? }
    }

    /// Apps reconnues à l'usage, et l'action qui les bascule une seule fois.
    private var switches: [String: OpenMethod] {
        get { (defaults.dictionary(forKey: "switches") as? [String: String] ?? [:]).compactMapValues { OpenMethod(rawValue: $0) } }
        set { defaults.set(newValue.mapValues { $0.rawValue }, forKey: "switches") }
    }

    /// Bascule une app connue pour ne rien ouvrir. Faux si l'action n'a pas pu partir.
    @MainActor
    private func toggle(_ target: Target, by method: OpenMethod, _ mine: Int, root: AXUIElement) async -> Bool {
        let picture = pictureKey(target.item)
        if method == .press {
            _ = await go(to: .nothing, target.item, mine, needsCurtain: false)
            var answer = await MenuBarAX.pressIcon(target.item, at: nil, in: lastBar, root: root)
            if answer == .refused, await recallIcons(mine, root: root) { answer = await MenuBarAX.pressIcon(target.item, at: nil, in: nil, root: root) }
            guard answer != .refused else { return false }
            if let picture {
                ordered = gallery.glyph(for: picture).map { (target.key, picture, $0) }
                gallery.expire(picture)   // son icône est restée cachée : la photographier au retour de la liste
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            return true
        }
        let before = picture.flatMap { gallery.glyph(for: $0) }   // ce que la liste montrait à l'utilisateur
        var isSent = false
        for attempt in 1...2 {
            guard var spot = await go(to: .everything, target.item, mine, needsCurtain: false, toClick: true), mine == session else { return isSent }
            if stillAt > Date() {   // pour la photographier ensuite : elle doit être à sa place
                await untilStill()
                guard mine == session, let now = await go(to: .everything, target.item, mine, needsCurtain: false, toClick: true), mine == session else { return isSent }
                spot = now
            }
            let clickedAt = Date()
            guard await click(at: spot, of: target.pid, root: root) else { continue }
            isSent = true
            guard let picture else { break }
            // Sur l'autre écran, son dessin n'est pas à la même taille : impossible de le comparer.
            func isUndrawn() -> Bool { cover.isElsewhere || (isFullScreen && undrawn.contains(picture)) }
            if isUndrawn() {
                gallery.turnOver(picture)
                break
            }
            switch await seesFlip(target, picture, from: before, in: spot.frame, since: clickedAt) {
            case true?:
                followPicture(target, picture, from: nil, in: spot.frame, since: clickedAt)
                return true
            case false? where attempt == 1:
                journal.note("\(target.name) : clic perdu, je recommence")
                cover.open(at: nil)
                continue
            case let seen:
                if seen == false { flipDelays[target.key] = nil }   // son dessin ne dit plus rien : ne plus recliquer
                if isUndrawn() { gallery.turnOver(picture) } else { followPicture(target, picture, from: before, in: spot.frame, since: clickedAt) }
            }
            break
        }
        try? await Task.sleep(nanoseconds: 50_000_000)   // un menu qui s'ouvre quand même doit avoir le temps de se montrer
        return isSent
    }

    /// Photographie l'icône jusqu'à ce qu'elle ait changé d'état. Faux si elle ne change pas, alors qu'elle le fait toujours, et bien plus vite : le clic
    /// s'est perdu, et rien d'autre ne le dirait. Nil si on n'en sait rien : un clic de trop annulerait le premier.
    @MainActor
    private func seesFlip(_ target: Target, _ picture: String, from before: Glyph?, in frame: CGRect, since start: Date) async -> Bool? {
        guard let before, let usual = flipDelays[target.key], let strip else { return nil }
        let move = movedAt
        var looks = 0, misses = 0
        while misses < 3 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            guard move == movedAt, hasOpened(target) == false else { return nil }
            guard let now = await shoot([(picture, frame)], in: strip, isStill: { move == self.movedAt }).seen[picture] else {
                misses = isFullScreen && undrawn.contains(picture) ? 3 : misses + 1
                continue
            }
            let waited = Date().timeIntervalSince(start)
            if now.hasFlipped(from: before) {
                flipDelays[target.key] = max(usual, waited)
                return true
            }
            looks += 1   // en compter plusieurs : un Mac très occupé est lent à photographier, et l'app, à répondre
            if looks >= 6, waited > max(0.5, usual * 2.5) { return false }
        }
        return nil
    }

    /// Vrai si l'app a ouvert ou fermé une fenêtre, ou est passée au premier plan, et que ça tient : un panneau refermé
    /// aussitôt ne compte pas. Un panneau encore en train de se fermer au moment du choix, puis revenu, compte.
    /// `reply` : réponse à un ordre direct. Un panneau met parfois du temps à venir, surtout la première fois, et un second
    /// appui le refermerait : patienter, davantage si l'ordre direct marche d'habitude ou si l'app, occupée, n'a pas répondu.
    /// Une app déjà devant n'a sans doute rien de plus à montrer.
    @MainActor
    private func reacted(_ target: Target, after reply: Reply? = nil) async -> Bool {
        func changed(_ now: (all: Set<Int>, popups: Set<Int>)) -> Bool { hasChanged(target, now) }
        let start = Date(), patience = target.wasFront ? 0.4 : target.learned == .press ? 1.2 : 0.8
        var looked = start
        while true {
            if changed(MenuBarAX.windows(of: target.pid)) {
                signAt = Date()
                try? await Task.sleep(nanoseconds: 150_000_000)
                let now = MenuBarAX.windows(of: target.pid)
                return changed(now) || now.popups.isEmpty == false
            }
            // Outlook, par exemple, n'ouvre pas son panneau par-dessus un plein écran, mais sur un autre bureau. Un clic n'y changerait rien.
            if let anywhere = target.anywhere, Date().timeIntervalSince(looked) > 0.1 {
                looked = Date()
                if MenuBarAX.popupsAnywhere(of: target.pid) != anywhere {
                    signAt = looked
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard changed(MenuBarAX.windows(of: target.pid)) == false else { continue }
                    wentElsewhere = true
                    return true
                }
            }
            let waited = Date().timeIntervalSince(start)
            if let reply {
                if reply.answer == .refused || waited > 2 || (reply.answer == .done && Date().timeIntervalSince(reply.at) > patience) { return false }
            } else if waited > 0.6 {
                return false
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }
    private var signAt = Date()   // première réaction de l'app, pour le journal

    private func hasChanged(_ target: Target, _ now: (all: Set<Int>, popups: Set<Int>)) -> Bool {
        now.all != target.before.all || (target.wasFront == false && isFrontmost(target.pid))
    }
    private func hasOpened(_ target: Target) -> Bool { hasChanged(target, MenuBarAX.windows(of: target.pid)) }

    // MARK: - Dessins des icônes, pour la liste

    /// Appelé quand le dessin d'une app qui s'allume et s'éteint change.
    var onPictures: () -> Void {
        get { gallery.onChange }
        set { gallery.onChange = newValue }
    }

    /// Le vrai dessin de l'icône d'une app qui s'allume et s'éteint, pour voir où elle en est. Nil pour les autres, si Tidybar ne
    /// l'a pas encore vue sortie, ou si c'est un texte.
    func picture(for item: OverflowItem) -> NSImage? { isSwitch(item) ? pictureKey(item).flatMap { gallery.picture(for: $0) } : nil }

    private func pictureKey(_ item: OverflowItem) -> String? { key(of: item.pid).map { item.rank == 0 ? $0 : "\($0)#\(item.rank)" } }

    /// Vrai si une app qui s'allume et s'éteint n'a pas été photographiée depuis une minute : Caffeine, par exemple, peut
    /// s'éteindre toute seule.
    private var needsPictures: Bool {
        guard CGPreflightScreenCaptureAccess() else { return false }
        let hopeless = isFullScreen ? undrawn : []
        return hidden.contains { item in isSwitch(item) && pictureKey(item).map { hopeless.contains($0) == false && gallery.isStale($0, after: 60) } == true }
    }

    /// Photographie ces icônes, et retient celles qu'un plein écran laisse vides : elles seront reprises au retour sur un bureau.
    @MainActor
    private func shoot(_ icons: [(key: String, frame: CGRect)], in strip: CGRect, isStill: () -> Bool) async -> IconGallery.Shot {
        let shot = await gallery.shoot(icons, in: strip, isStill: isStill)
        undrawn.subtract(shot.seen.keys)
        if shot.blank.isEmpty == false && isFullScreen {
            undrawn.formUnion(shot.blank)
            shot.blank.forEach { gallery.expire($0) }
        }
        return shot
    }

    /// Liste ouverte : sort les icônes derrière le rideau, seulement s'il faut en photographier. Elles y restent, car ces apps ont besoin d'être
    /// sorties : au choix, il ne reste qu'à cliquer. Les ranger pour une autre app prend bien moins de temps.
    @MainActor
    private func showcase(_ mine: Int) {
        guard mine == session, askedIn != mine, opening == false, reveal == .nothing, needsPictures else { return }
        wish += 1
        let number = wish, previous = lastWish
        func isCurrent() -> Bool { mine == self.session && number == self.wish }
        lastWish = Task { @MainActor in
            _ = await previous?.value
            if self.cover.isWide, await self.shootIcons(mine) { return nil }
            guard isCurrent(), let root = MenuBarAX.root(), await self.raiseCurtain(needed: true, while: isCurrent) else { return nil }
            await self.move(to: .everything, mine, root: root)
            self.expireLater(mine)
            Task { @MainActor in await self.shootIcons(mine) }   // à part : une ligne survolée n'a pas à attendre la photo
            return nil
        }
    }

    /// Photographie les icônes des apps qui s'allument et s'éteignent, sorties ou sous le cache large, une fois la barre immobile. Faux s'il en
    /// manque une, rangée derrière la flèche.
    @MainActor
    @discardableResult
    private func shootIcons(_ mine: Int) async -> Bool {
        let move = movedAt, state = reveal
        func isStill() -> Bool { mine == session && move == movedAt && reveal == state && opening == false }
        await untilStill()
        await untilNothingSlides(while: isStill)
        guard isStill(), let root = MenuBarAX.root() else { return false }
        let bar = await MenuBarAX.read(root)
        guard isStill(), let strip = OverflowModel.barFrame(in: bar) else { return false }
        // La copie d'un autre bureau, en retard, donnerait la place d'une autre icône.
        let sure = own.hidesNeighbours ? OverflowModel.windowsUpToDate(in: bar, small: true, ownPID: ownPID, ownName: "Tidybar") : Set(bar.children.indices)
        let here = onScreen(bar)
        func place(_ item: OverflowItem) -> CGRect? {
            if state == .nothing { return here.flatMap { OverflowModel.shownFrame(of: item, in: $0) } }
            return OverflowModel.iconPaths(in: bar, item).first { sure.contains($0[0]) }.flatMap { OverflowModel.node(at: Array($0.prefix(2)), in: bar)?.frame }
        }
        var isComplete = true
        let icons = hidden.filter { isSwitch($0) }.compactMap { item -> (key: String, frame: CGRect)? in
            guard let key = pictureKey(item) else { return nil }
            guard let frame = place(item), frame.width > 0, strip.contains(frame) else {
                if state == .nothing { isComplete = false } else { gallery.skip(key) }
                return nil
            }
            return (key, frame)
        }
        let start = Date(), changed = await shoot(icons, in: strip, isStill: isStill).changed
        journal.note("icônes photographiées en \(milliseconds(since: start)) ms : \(icons.count), dont \(changed.count) nouveaux dessins")
        checkOrder()
        return isComplete
    }

    /// Après une bascule, photographie l'icône jusqu'à ce que son dessin ne soit plus `before` : il faut parfois un moment à l'app. Nil : c'est déjà fait.
    private func followPicture(_ target: Target, _ key: String, from before: Glyph?, in frame: CGRect, since start: Date) {
        guard let strip else { return }
        let move = movedAt, state = reveal
        func isStill() -> Bool { move == movedAt && reveal == state }
        Task { @MainActor in
            await self.untilStill()
            if before != nil { self.gallery.expire(key) }   // si on ne voit rien venir, regarder de nouveau à la prochaine ouverture de la liste
            for pause in before == nil ? [] : [30, 50, 80, 120, 200, 400, 600] as [UInt64] {
                try? await Task.sleep(nanoseconds: pause * 1_000_000)
                guard isStill() else { return }
                let shot = await self.shoot([(key, frame)], in: strip, isStill: isStill)
                guard shot.changed.isEmpty == false else { continue }
                self.journal.note("nouveau dessin après \(self.milliseconds(since: start)) ms")
                // La prochaine fois, un clic perdu se remarquera.
                if let before, shot.seen[key]?.hasFlipped(from: before) == true { self.flipDelays[target.key] = max(self.flipDelays[target.key] ?? 0, Date().timeIntervalSince(start)) }
                break
            }
            // Une animation, ou une icône encore enfoncée : regarder une dernière fois.
            try? await Task.sleep(nanoseconds: 350_000_000)
            if isStill() { _ = await self.shoot([(key, frame)], in: strip, isStill: isStill) }
        }
    }

    // MARK: - Sortir et ranger les icônes à la demande

    func toggleIcons() {
        if iconsAreOut { putAway(); return }
        session += 1
        opening = false
        let mine = session
        Task { @MainActor in
            guard let root = MenuBarAX.root() else { return }
            self.remember(await MenuBarAX.read(root))   // sans quoi la flèche d'un bureau créé depuis resterait repliée
            await self.move(to: .everything, mine, root: root)
            guard mine == self.session else { return }
            self.iconsAreOut = true
            self.curtain.hide()
            self.cover.resume()
            self.cover.refreshSoon()
        }
    }

    /// Range tout : liste fermée sans choix, panneau fermé, ou icônes sorties à la demande.
    func putAway() {
        if iconsAreOut { gallery.expire() }   // l'utilisateur a pu cliquer dessus
        session += 1
        opening = false
        iconsAreOut = false
        let mine = session
        Task { @MainActor in await self.tidy(mine) }
    }

    // MARK: - Ce que Tidybar retient pour chaque app

    private func key(of pid: Int32) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }

    private func method(for key: String?) -> OpenMethod? {
        guard let key, unsure.contains(key) == false else { return nil }
        return (defaults.dictionary(forKey: Self.methodsKey)?[key] as? String).flatMap { OpenMethod(rawValue: $0) } ?? OpenMethod.known[key]
    }

    private func learn(_ method: OpenMethod, for key: String) {
        unsure.remove(key)
        var all = defaults.dictionary(forKey: Self.methodsKey) ?? [:]
        all[key] = method.rawValue
        defaults.set(all, forKey: Self.methodsKey)
    }
    private static let methodsKey = "openMethods2", needsIconKey = "needsIcon2"

    /// Deux échecs de suite : la fois d'après, tout réessayer. Un seul ne suffit pas, car tout réessayer
    /// coûte plus d'une seconde aux apps qui ignorent l'ordre direct, comme PasteNow.
    private func settle(_ key: String, opened: Bool) {
        failures[key] = opened ? 0 : (failures[key] ?? 0) + 1
        if failures[key] == 2 {
            failures[key] = 0
            unsure.insert(key)
        }
    }

    /// Apps dont le panneau se ferme quand leur icône est rangée.
    private func needsIcon(_ key: String) -> Bool {
        key == "com.apple.weather.menu" || defaults.stringArray(forKey: Self.needsIconKey)?.contains(key) == true
    }

    private func rememberNeedsIcon(_ key: String) {
        defaults.set((defaults.stringArray(forKey: Self.needsIconKey) ?? []) + [key], forKey: Self.needsIconKey)
    }

    // MARK: - Mode essai

    /// Note où est chaque icône, bureau par bureau.
    func noteBar() {
        Task { @MainActor in
            guard let root = MenuBarAX.root() else { return }
            let bar = await MenuBarAX.read(root)
            journal.note("état : sorties \(iconsAreOut), sorti \(reveal), rideau \(curtain.isUp), barre choisie \(OverflowModel.barFrame(in: bar) ?? .null)")
            for (window, line) in zip(bar.children.filter { $0.role == "AXWindow" }, OverflowModel.summary(of: bar)) {
                let f = window.frame, apps = OverflowModel.appCount(in: window)
                journal.note("état : barre en \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width)) × \(Int(f.height)), \(apps) apps : \(line)")
            }
            journal.note("état : repère de Tidybar \(own.midX.map { "\(Int($0))" } ?? "inconnu"), largeur \(Int(own.item.length))")
        }
    }

    /// Image de la barre telle qu'on la voit, sans interroger l'accessibilité.
    func photograph() {
        Task { @MainActor in await self.photographBar(.screen) }
    }

    // MARK: - Divers

    /// Vrai si l'utilisateur est dans une app en plein écran, où macOS cache la barre.
    private var isFullScreen: Bool { Desktops.on(own.screen).map { $0.full.contains($0.current) } ?? false }

    private func isFrontmost(_ pid: Int32) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func milliseconds(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    /// Image de la barre au moment d'un échec, à côté du journal. Elle reste sur ce Mac, et s'arrête au bas
    /// de la barre : jamais le contenu d'une fenêtre.
    @MainActor
    private func photographBar(_ subject: BarCamera.Subject = .bar) async {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), let strip,
              let image = await BarCamera.capture(strip, subject) else { return }
        let url = journal.url.deletingLastPathComponent().appendingPathComponent("Tidybar-barre.png")
        BarCamera.save(image, to: url)
        journal.note("image de la barre : \(url.lastPathComponent)")
    }
}
#endif
