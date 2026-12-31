#if os(macOS)
import AppKit
import ApplicationServices
import TidybarCore

/// Accès en lecture à la barre des menus de macOS 27 (processus MenuBarAgent), via l'Accessibilité.
enum MenuBarAX {
    static func agentPID() -> pid_t? {
        if let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName == "MenuBarAgent" || ($0.bundleIdentifier ?? "").hasSuffix("MenuBarAgent")
        }) { return app.processIdentifier }
        let wins = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in wins where (w[kCGWindowOwnerName as String] as? String) == "MenuBarAgent" {
            if let pid = w[kCGWindowOwnerPID as String] as? Int32 { return pid }
        }
        return nil
    }

    static func root() -> AXUIElement? {
        guard let pid = agentPID() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    /// Délai maximal de réponse d'une app (évite de bloquer Tidybar si une app ne répond pas).
    static func setGlobalTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }

    // MARK: - La pastille d'activité

    private static let lock = NSLock()
    private static var usedAt = Date.distantPast, woke = Date.distantPast

    /// Premier usage de l'accessibilité après une pause. macOS allume alors sa pastille, 100 à 200 ms plus tard, et toutes les icônes glissent. Il
    /// l'éteint 75 s après le dernier usage.
    static var wokeAt: Date {
        lock.lock()
        defer { lock.unlock() }
        return woke
    }
    /// Secondes depuis le dernier usage.
    static var sinceUse: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(usedAt)
    }
    private static func noteUse() {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(usedAt) > 60 { woke = now }
        usedAt = now
    }

    // MARK: - Lire

    /// Copie l'arbre, sans descendre dans les fenêtres des apps ni dans leurs menus (inutiles et lents).
    static func snapshot(_ e: AXUIElement, depth: Int = 0, maxDepth: Int = 5) -> AXNode {
        if depth == 0 { noteUse() }
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        let role = str(e, kAXRoleAttribute)
        let f = frame(e)
        let skip = (role == "AXWindow" && depth >= 2) || (role == "AXMenuBar" && f.width >= 1000)
        let kids = depth < maxDepth && skip == false ? children(e) : []
        var node = AXNode(role: role, subrole: str(e, kAXSubroleAttribute),
                          title: str(e, kAXTitleAttribute), desc: str(e, kAXDescriptionAttribute),
                          identifier: str(e, "AXIdentifier"), frame: f, pid: pid,
                          children: kids.map { snapshot($0, depth: depth + 1, maxDepth: maxDepth) })
        if depth == 1 && role == "AXWindow" {
            node.hasNotch = f.origin == notchedScreen
            node.identifier = "\(CFHash(e))"
        }
        return node
    }

    /// Coin de l'écran à encoche, en haut à gauche. Gardé à part : la barre se lit en arrière-plan, où il ne faut pas interroger NSScreen.
    private static var notchedScreen: CGPoint?
    /// À appeler au lancement, et quand un écran change.
    static func findNotch() { notchedScreen = NSScreen.withNotch?.tidyDisplayID.map { CGDisplayBounds($0).origin } }

    /// Où finissent les menus de cette app, en haut de l'écran. Nil si elle ne répond pas.
    static func menusEnd(of pid: Int32) async -> CGFloat? {
        await inBackground {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let bar = attr(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
            return children(unsafeBitCast(bar, to: AXUIElement.self)).suffix(4).map { frame($0) }.filter { $0.width > 0 }.map(\.maxX).max()
        }
    }

    static func element(at path: [Int], from root: AXUIElement) -> AXUIElement? {
        var e = root
        for i in path {
            let k = children(e)
            guard i >= 0, i < k.count else { return nil }
            e = k[i]
        }
        return e
    }

    /// Réponse d'une app à un ordre. `silent` : elle n'a pas répondu à temps, alors que l'ordre est bien arrivé. C'est le cas
    /// d'une app occupée, ou qui montre un menu : elle ne répond qu'à sa fermeture.
    enum Answer { case done, silent, refused }

    @discardableResult
    static func press(_ e: AXUIElement) -> Answer {
        switch AXUIElementPerformAction(e, kAXPressAction as CFString) {
        case .success: return .done
        case .cannotComplete: return .silent
        default: return .refused
        }
    }

    /// Fenêtres d'une app visibles à l'écran, sans les info-bulles (couche 103) ni les minuscules.
    /// `popups` : seulement ses menus et panneaux, pas ses fenêtres normales.
    /// Uniquement celles de l'app : la fenêtre de la pastille de macOS ne doit pas compter.
    static func windows(of pid: Int32) -> (all: Set<Int>, popups: Set<Int>) { windows(of: pid, .optionOnScreenOnly) }

    /// Ses menus et panneaux ouverts sur n'importe quel bureau, à l'écran ou non. Bien plus long : 5 à 10 ms.
    static func popupsAnywhere(of pid: Int32) -> Set<Int> { windows(of: pid, .optionAll).popups.filter { Desktops.contain($0) } }

    private static func windows(of pid: Int32, _ which: CGWindowListOption) -> (all: Set<Int>, popups: Set<Int>) {
        let list = CGWindowListCopyWindowInfo([which], kCGNullWindowID) as? [[String: Any]] ?? []
        var all = Set<Int>(), popups = Set<Int>()
        for w in list {
            guard let owner = w[kCGWindowOwnerPID as String] as? Int32, owner == pid,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let layer = w[kCGWindowLayer as String] as? Int, layer != 103,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 40, bounds.height >= 40 else { continue }
            all.insert(number)
            if layer > 0 { popups.insert(number) }
        }
        return (all, popups)
    }

    /// Zones de cette barre cachées par l'encoche (positions horizontales). Vide sur un écran externe.
    static func notchZones(of bar: AXNode) -> [ClosedRange<CGFloat>] {
        guard let frame = OverflowModel.barFrame(in: bar) else { return notchZones() }
        return notchZones().filter { frame.minX < $0.lowerBound && $0.upperBound < frame.maxX }
    }

    private static func notchZones() -> [ClosedRange<CGFloat>] {
        var zones: [ClosedRange<CGFloat>] = []
        for s in NSScreen.screens {
            guard let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea else { continue }
            let lo = s.frame.minX + left.width, hi = s.frame.maxX - right.width
            if lo < hi { zones.append(lo...hi) }
        }
        return zones
    }

    /// Déplie ou replie la flèche sur tous les bureaux, d'après ce que la barre annonce. Rend les copies de la barre où
    /// elle a été pressée.
    @discardableResult
    static func setArrows(expanded: Bool, root: AXUIElement) -> Set<Int> {
        pressArrows(in: snapshot(root, maxDepth: 3), expanded: expanded, root: root, onlyIfAll: false)
    }

    /// La barre a pu changer depuis `bar` : vérifier que ce sont bien les flèches, pour ne jamais presser l'icône d'une app.
    private static func pressArrows(in bar: AXNode, expanded: Bool, root: AXUIElement, onlyIfAll: Bool) -> Set<Int> {
        let paths = OverflowModel.arrowsToPress(in: bar, toExpand: expanded)
        let arrows = paths.compactMap { path in element(at: path, from: root).map { (window: path[0], element: $0) } }.filter {
            let now = snapshot($0.element, maxDepth: 0)
            return now.identifier.hasPrefix(OverflowModel.indicatorPrefix) && OverflowModel.isExpanded(now) != expanded
        }
        guard onlyIfAll == false || arrows.count == paths.count else { return [] }
        arrows.forEach { press($0.element) }
        return Set(arrows.map { $0.window })
    }

    /// Lecture en arrière-plan : la liste et le reste de l'interface ne se figent pas.
    static func read(_ root: AXUIElement, maxDepth: Int = 3) async -> AXNode {
        await inBackground { snapshot(root, maxDepth: maxDepth) }
    }

    /// Déplie la flèche. `bar` : lecture récente, pour presser tout de suite : relire la barre prendrait 50 ms.
    static func unfold(knowing bar: AXNode?, root: AXUIElement) async -> Set<Int> {
        await inBackground {
            if let bar, case let pressed = pressArrows(in: bar, expanded: true, root: root, onlyIfAll: true), pressed.isEmpty == false { return pressed }
            return setArrows(expanded: true, root: root)
        }
    }

    /// Presse ces flèches, trouvées dans une lecture récente. Vérifie que ce sont bien elles, pour ne jamais presser
    /// l'icône d'une app.
    static func pressArrows(_ paths: [[Int]], root: AXUIElement) async {
        await inBackground {
            paths.compactMap { element(at: $0, from: root) }.filter { str($0, "AXIdentifier").hasPrefix(OverflowModel.indicatorPrefix) }.forEach { press($0) }
        }
    }

    /// Icône à suivre pendant que la barre bouge, et la nôtre, qui doit d'abord s'être faite petite. Une paire par copie de la
    /// barre : celle d'un autre bureau n'est parfois mise à jour qu'une seconde plus tard, il faut donc regarder dans toutes.
    struct Tracked {
        let pid: Int32
        let copies: [(icon: AXUIElement, own: AXUIElement?)]
    }

    /// Nil si la barre a changé depuis la lecture `bar` : les éléments y sont repérés par leur rang, il faut la relire. `screen` : chercher
    /// seulement sur cet écran.
    static func track(_ item: OverflowItem, in bar: AXNode, on screen: CGRect?, ownPID: Int32, root: AXUIElement) async -> Tracked? {
        await inBackground {
            let copies = OverflowModel.iconPaths(in: bar, item, on: screen).compactMap { path -> (icon: AXUIElement, own: AXUIElement?)? in
                guard let icon = element(at: path, from: root), holds(icon, item.pid) else { return nil }
                let own = OverflowModel.ownGroupPath(in: bar, window: path[0], ownPID: ownPID, ownName: "Tidybar").flatMap { element(at: $0, from: root) }
                return (icon, own.flatMap { holds($0, ownPID) ? $0 : nil })
            }
            return copies.isEmpty ? nil : Tracked(pid: item.pid, copies: copies)
        }
    }

    /// Icône sortie : où la toucher, et l'élément qui s'y trouve. Pour Météo, c'est le seul qui réponde à un ordre.
    struct Spot { let point: CGPoint, frame: CGRect, element: AXUIElement }

    /// Où l'icône est sortie, d'après les copies à jour de la barre : presque toujours un seul endroit, ou aucun. Prend 1 ms.
    static func places(of tracked: Tracked, waitForOwn: Bool) async -> [CGRect] {
        await inBackground {
            tracked.copies.reduce(into: []) { found, copy in
                if waitForOwn, let own = copy.own, frame(own).width >= 30 { return }   // copie en retard
                let f = frame(copy.icon)
                if f.width > 0, found.contains(f) == false { found.append(f) }
            }
        }
    }

    /// Nil si l'icône n'est pas encore là, ou si autre chose la recouvre : la pastille d'activité réagit au-delà de
    /// son dessin, et macOS seul sait ce qu'un clic toucherait. Prend 1 à 3 ms.
    static func spot(at place: CGRect, of pid: Int32, root: AXUIElement) async -> Spot? {
        await inBackground {
            for part in [0.5, 0.75, 0.25] as [CGFloat] {
                let point = CGPoint(x: place.minX + place.width * part, y: place.midY)
                if let element = element(at: point, root: root, of: pid) { return Spot(point: point, frame: place, element: element) }
            }
            return nil
        }
    }

    /// Ce que macOS toucherait là, pour comprendre un échec.
    static func whatIs(at p: CGPoint, root: AXUIElement) async -> String {
        await inBackground {
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &found) == .success, let found else { return "rien" }
            let n = snapshot(found, maxDepth: 0)
            return "\(n.role) \(n.identifier.isEmpty ? n.title : n.identifier), app \(n.pid), x \(Int(n.frame.minX)) + \(Int(n.frame.width))"
        }
    }

    /// Où chaque copie de la barre place l'icône, et la largeur qu'elle donne à la nôtre.
    static func frames(of tracked: Tracked) async -> [(icon: CGRect, own: CGFloat?)] {
        await inBackground { tracked.copies.map { (frame($0.icon), $0.own.map { frame($0).width }) } }
    }

    /// Vrai si cet élément est à cette app ou, pour un groupe, qui est à macOS, s'il contient quelque chose à elle.
    private static func holds(_ e: AXUIElement, _ pid: Int32, depth: Int = 2) -> Bool {
        var owner: pid_t = 0
        guard AXUIElementGetPid(e, &owner) == .success else { return false }
        return owner == pid || (depth > 0 && children(e).contains { holds($0, pid, depth: depth - 1) })
    }

    /// Donne à une icône l'ordre de s'ouvrir.
    /// `spot` : si l'icône est sortie, l'élément trouvé à sa place.
    /// `bar` : lecture récente, qui dit où chercher. Si la barre a bougé depuis, on la relit.
    static func pressIcon(_ item: OverflowItem, at spot: Spot?, in bar: AXNode?, root: AXUIElement) async -> Answer {
        await inBackground {
            if let spot { return press(spot.element) }
            for known in [bar, nil] {
                let now = known ?? snapshot(root, maxDepth: 3)
                guard let path = OverflowModel.iconPath(in: now, item), let icon = element(at: path, from: root), holds(icon, item.pid) else { continue }
                if path.count == 3 { return press(icon) }
                // Pas de bouton à elle dans la barre, comme Caffeine : son icône est plus bas, dans les menus de l'app.
                if let deeper = OverflowModel.pressPath(in: snapshot(icon, depth: 2), pid: item.pid).flatMap({ element(at: $0, from: icon) }) { return press(deeper) }
            }
            // Introuvable à sa place : la chercher partout, ce qui prend plus de 200 ms.
            guard let path = OverflowModel.pressPath(in: snapshot(root), pid: item.pid),
                  let icon = element(at: path, from: root) else { return .refused }
            return press(icon)
        }
    }

    private static func element(at p: CGPoint, root: AXUIElement, of pid: Int32) -> AXUIElement? {
        var found: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &found) == .success, let found,
              AXUIElementGetPid(found, &owner) == .success, owner == pid else { return nil }
        return found
    }

    private static func inBackground<T>(_ work: @escaping () -> T) async -> T {
        noteUse()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async { continuation.resume(returning: work()) }
        }
    }

    /// Fenêtres de macOS ouvertes par la pastille d'activité, pour pouvoir les refermer.
    static func systemPopups() -> Set<Int> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { w -> Int? in
            guard let owner = w[kCGWindowOwnerName as String] as? String,
                  owner == "MenuBarAgent" || owner.contains("Visual"),
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 150, bounds.height >= 60 else { return nil }
            return w[kCGWindowNumber as String] as? Int
        })
    }

    // MARK: - Lecture des attributs (sans conversion conditionnelle vers un type CoreFoundation)

    private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func str(_ e: AXUIElement, _ name: String) -> String { (attr(e, name) as? String) ?? "" }
    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }
    private static func axValue(_ o: AnyObject?) -> AXValue? {
        guard let o = o, CFGetTypeID(o) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(o, to: AXValue.self)
    }
    private static func frame(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v = axValue(attr(e, kAXPositionAttribute)) { AXValueGetValue(v, .cgPoint, &p) }
        if let v = axValue(attr(e, kAXSizeAttribute)) { AXValueGetValue(v, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }
}
#endif
