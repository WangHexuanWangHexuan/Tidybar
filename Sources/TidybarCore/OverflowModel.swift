import Foundation
#if canImport(CoreGraphics)
@_exported import CoreGraphics   // CGRect.maxX, .width… sur macOS
#endif

/// Copie figée d'un élément d'accessibilité (testable sans macOS).
public struct AXNode: Equatable, Sendable {
    public var role: String
    public var subrole: String
    public var title: String
    public var desc: String
    public var identifier: String
    public var frame: CGRect          // coordonnées écran, origine en haut à gauche
    public var pid: Int32
    public var children: [AXNode]
    public var hasNotch = false       // pour une barre : celle d'un écran à encoche. Son `identifier` la distingue de ses copies
    public init(role: String, subrole: String = "", title: String = "", desc: String = "",
                identifier: String = "", frame: CGRect = .zero, pid: Int32 = 0, children: [AXNode] = []) {
        self.role = role; self.subrole = subrole; self.title = title; self.desc = desc
        self.identifier = identifier; self.frame = frame; self.pid = pid; self.children = children
    }
}

/// Une icône de la barre. `rank` départage celles d'une même app : 0 pour la première, dans l'ordre où macOS les donne.
public struct OverflowItem: Equatable, Sendable {
    public var name: String
    public var pid: Int32
    public var rank: Int
    public init(name: String, pid: Int32, rank: Int = 0) { self.name = name; self.pid = pid; self.rank = rank }
    public func isSameIcon(as other: OverflowItem) -> Bool { pid == other.pid && rank == other.rank }
}

/// Lecture de la barre des menus de macOS 27 (processus MenuBarAgent).
/// MenuBarAgent expose plusieurs fenêtres : la « vraie » barre (celle qui contient les apps)
/// et des copies. La flèche de macOS a pour identifiant « menu-bar-overflow-indicator »,
/// suivi de « -expanded » quand elle est dépliée.
public enum OverflowModel {
    public static let indicatorPrefix = "menu-bar-overflow-indicator"

    /// Barres où agir : celles d'un seul écran, une par bureau. Mélanger deux écrans donnerait une liste fausse.
    /// C'est celui du Mac, s'il a une encoche : c'est elle qui fait déborder les icônes. Sinon l'écran principal, qui commence au
    /// point (0, 0), si quelque chose y déborde. Sinon, un autre où quelque chose déborde.
    static func bars(in root: AXNode) -> [Int] {
        let windows = root.children.indices.filter { root.children[$0].role == "AXWindow" }
        func isMain(_ i: Int) -> Bool { near(root.children[i].frame.origin, .zero) }
        let overflowing = windows.filter { firstPath(in: root.children[$0], where: isArrow) != nil }
        guard let chosen = windows.first(where: { root.children[$0].hasNotch }) ?? overflowing.first(where: isMain) ?? overflowing.first
                ?? windows.first(where: isMain) ?? windows.first else { return [] }
        return windows.filter { near(root.children[$0].frame.origin, root.children[chosen].frame.origin) }
    }
    private static func center(of bar: AXNode) -> CGPoint { CGPoint(x: bar.frame.midX, y: bar.frame.midY) }
    private static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1 && abs(a.y - b.y) < 1 }
    private static func isArrow(_ n: AXNode) -> Bool { n.identifier.hasPrefix(indicatorPrefix) }

    /// Indice de la vraie barre : parmi celles où agir, la fenêtre qui contient le plus d'apps.
    public static func mainWindowIndex(in root: AXNode) -> Int? {
        var best: (index: Int, count: Int)?
        for i in bars(in: root) {
            let n = appCount(in: root.children[i])
            if n > (best?.count ?? -1) { best = (i, n) }
        }
        return best?.index
    }

    /// La barre du bureau qui est à l'écran, seule. macOS en garde une copie par bureau, et la flèche n'y est pas toujours au même endroit : les
    /// longs menus d'une app poussent une icône de plus derrière elle. Rien ne dit laquelle est à l'écran, mais notre icône y est à sa vraie
    /// place, `x`. Nil si aucune ne correspond : macOS ne les a pas encore mises à jour, ou notre icône est sur un autre écran que la flèche.
    public static func onScreen(_ root: AXNode, ownAt x: CGFloat, ownPID: Int32, ownName: String) -> AXNode? {
        copies(of: root).first { ownGroupFrame(in: $0, ownPID: ownPID, ownName: ownName).map { abs($0.midX - x) <= 3 } == true }
    }

    /// Chaque copie de la barre, seule, pour l'écran où agir. Dans l'ordre de macOS, qui ne dit rien des bureaux (`BarCopies`).
    public static func copies(of root: AXNode) -> [AXNode] {
        bars(in: root).map { w in
            var one = root
            one.children = [root.children[w]]
            return one
        }
    }

    /// Cadre de la vraie barre, donc de l'écran où elle se trouve.
    public static func barFrame(in root: AXNode) -> CGRect? {
        mainWindowIndex(in: root).map { root.children[$0].frame }.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    }

    public static func appCount(in window: AXNode) -> Int {
        window.children.filter { g in firstNode(in: g, maxDepth: 2) { $0.role == "AXApplication" } != nil }.count
    }

    /// Chemin de la flèche, pris dans la vraie barre en priorité.
    public static func indicatorPath(in root: AXNode) -> [Int]? {
        let order = (mainWindowIndex(in: root).map { [$0] } ?? []) + bars(in: root)
        return order.lazy.compactMap { i in firstPath(in: root.children[i], where: isArrow).map { [i] + $0 } }.first
    }

    public static func arrowFrame(in root: AXNode) -> CGRect? { indicatorPath(in: root).flatMap { node(at: $0, in: root)?.frame } }

    /// Flèches à presser pour les mettre toutes dans l'état voulu. macOS 27.3 garde une barre par bureau et
    /// n'indique pas laquelle est à l'écran : il faut donc agir sur toutes celles de l'écran choisi. Pour
    /// replier, sur celles de tous les écrans : rien ne doit rester déplié si l'écran choisi a changé.
    public static func arrowsToPress(in root: AXNode, toExpand: Bool) -> [[Int]] {
        let windows = toExpand ? bars(in: root) : root.children.indices.filter { root.children[$0].role == "AXWindow" }
        return windows.compactMap { i in
            guard let p = firstPath(in: root.children[i], where: isArrow),
                  let arrow = node(at: p, in: root.children[i]), isExpanded(arrow) != toExpand else { return nil }
            return [i] + p
        }
    }

    /// Flèches de ces copies de la barre, quel que soit l'état annoncé.
    public static func arrows(in root: AXNode, windows: Set<Int>) -> [[Int]] {
        windows.sorted().compactMap { i in
            guard root.children.indices.contains(i), root.children[i].role == "AXWindow" else { return nil }
            return firstPath(in: root.children[i], where: isArrow).map { [i] + $0 }
        }
    }

    /// Flèches à presser pour que toutes soient repliées. Une copie à jour (`upToDate`) dit vrai : macOS a pu replier la
    /// sienne lui-même, par exemple quand une autre app passe au premier plan, et la presser la déplierait. Une copie en
    /// retard annonce encore l'ancien état : se fier alors à ce que Tidybar y a déplié (`unfolded`).
    public static func arrowsToFold(in root: AXNode, unfolded: Set<Int>, upToDate: Set<Int>) -> [[Int]] {
        arrows(in: root, windows: Set(root.children.indices)).filter { path in
            upToDate.contains(path[0]) ? node(at: path, in: root).map(isExpanded) == true : unfolded.contains(path[0])
        }
    }

    /// Vrai si la flèche de la vraie barre est repliée, ou absente. La liste des apps cachées ne se lit qu'à ce
    /// moment-là. Une flèche restée dépliée sur un autre bureau ne compte pas.
    public static func isCollapsed(_ root: AXNode) -> Bool {
        guard let path = indicatorPath(in: root), let arrow = node(at: path, in: root) else { return true }
        return isExpanded(arrow) == false
    }

    public static func node(at path: [Int], in root: AXNode) -> AXNode? {
        var n = root
        for i in path {
            guard i >= 0, i < n.children.count else { return nil }
            n = n.children[i]
        }
        return n
    }

    /// Vrai si la flèche est dépliée (les icônes cachées s'affichent alors à gauche de l'encoche).
    public static func isExpanded(_ indicator: AXNode) -> Bool {
        let d = indicator.desc.lowercased()
        return indicator.identifier.hasSuffix("-expanded") || d.contains("masquer") || d.contains("hide")
    }

    /// Icônes à montrer dans la liste, de gauche à droite, sans la nôtre : celles que la flèche repliée
    /// cache. Avec `leftOfOwn`, toutes celles à gauche de notre icône, même ressorties un moment.
    /// `whole` : la lecture entière, pour les noms, si `root` n'en est qu'une copie. `nameOf` : le nom d'un processus, d'après le système. Quand il n'y a
    /// qu'un bureau, la barre ne donne parfois celui de presque aucune app.
    public static func hiddenItems(in root: AXNode, of whole: AXNode? = nil, ownPID: Int32, ownName: String, leftOfOwn: Bool,
                                   nameOf: (Int32) -> String? = { _ in nil }) -> [OverflowItem] {
        guard let m = mainWindowIndex(in: root),
              let limit = hidingLimit(in: root, ownPID: ownPID, ownName: ownName, leftOfOwn: leftOfOwn) else { return [] }
        // Une copie de la barre ne donne pas toujours les noms : les prendre où ils sont, d'après le processus.
        var names: [Int32: String] = [:]
        for window in (whole ?? root).children where window.role == "AXWindow" {
            for group in window.children {
                if let app = firstNode(in: group, maxDepth: 2, where: { $0.role == "AXApplication" && $0.title.isEmpty == false }) { names[app.pid] = app.title }
            }
        }
        var count: [Int32: Int] = [:]
        var found: [(x: CGFloat, item: OverflowItem)] = []
        for group in root.children[m].children where group.frame.width > 0 {
            guard let icon = icon(in: group, notOf: root.pid), icon.pid != ownPID else { continue }
            let rank = count[icon.pid, default: 0]
            count[icon.pid] = rank + 1
            let name = names[icon.pid] ?? nameOf(icon.pid) ?? icon.title
            guard name.isEmpty == false, group.frame.minX < limit else { continue }
            found.append((group.frame.minX, OverflowItem(name: name, pid: icon.pid, rank: rank)))
        }
        // Tri stable : cachées, deux icônes de même largeur sont au même endroit.
        let items = found.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map { $0.element.item }
        // Plusieurs icônes pour une app : ajouter le nom de chacune, ou un numéro s'il ne les distingue pas.
        return items.map { item in
            let twins = items.filter { $0.pid == item.pid }
            guard twins.count > 1, let place = twins.firstIndex(of: item) else { return item }
            let titles = twins.map { buttonTitle(in: root, $0) ?? "" }
            var named = item
            named.name += Set(titles).count == twins.count && titles.contains("") == false ? " – \(titles[place])" : " (\(place + 1))"
            return named
        }
    }

    /// Ce qui est à gauche de ce point est caché : la flèche repliée ou, avec `leftOfOwn`, notre icône.
    private static func hidingLimit(in root: AXNode, ownPID: Int32, ownName: String, leftOfOwn: Bool) -> CGFloat? {
        let arrow = indicatorPath(in: root).flatMap { node(at: $0, in: root) }
        return [arrow.flatMap { isExpanded($0) ? nil : $0.frame.minX },
                leftOfOwn ? ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName)?.minX : nil].compactMap { $0 }.max()
    }

    /// Vrai si l'utilisateur voit déjà cette icône dans la barre, par exemple après l'avoir glissée à droite avec ⌘.
    public static func isVisible(_ item: OverflowItem, in root: AXNode, ownPID: Int32, ownName: String, leftOfOwn: Bool) -> Bool {
        guard let limit = hidingLimit(in: root, ownPID: ownPID, ownName: ownName, leftOfOwn: leftOfOwn),
              let group = iconPath(in: root, item).flatMap({ node(at: Array($0.prefix(2)), in: root) }) else { return false }
        return group.frame.width > 0 && group.frame.minX >= limit
    }

    /// Place de cette icône, si elle est vraiment dans la barre, et non rangée derrière la flèche repliée.
    public static func shownFrame(of item: OverflowItem, in root: AXNode) -> CGRect? {
        guard let frame = iconPath(in: root, item).flatMap({ node(at: Array($0.prefix(2)), in: root) })?.frame, frame.width > 0 else { return nil }
        let arrow = indicatorPath(in: root).flatMap { node(at: $0, in: root) }.flatMap { isExpanded($0) ? nil : $0 }
        return frame.minX >= arrow?.frame.minX ?? frame.minX ? frame : nil
    }

    /// Ordre alphabétique, comme dans le Finder : ni les majuscules ni les accents ne comptent. À nom égal, l'ordre reste le même.
    public static func alphabetical(_ items: [OverflowItem]) -> [OverflowItem] {
        items.enumerated().sorted { a, b in
            let order = a.element.name.localizedStandardCompare(b.element.name)
            return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
        }.map { $0.element }
    }

    /// Liste mise à jour : les apps connues restent en tête, les nouvelles vont à la fin.
    /// Derrière notre icône étirée, macOS oublie parfois des icônes, faute de place : une app ne quitte la liste
    /// que si la lecture est complète (`complete`), ou si son icône est maintenant visible dans la barre.
    public static func merge(known: [OverflowItem], now: [OverflowItem], complete: Bool,
                             isVisible: (OverflowItem) -> Bool = { _ in false }) -> [OverflowItem] {
        let kept = known.compactMap { old in now.first { $0.isSameIcon(as: old) } ?? (complete || isVisible(old) ? nil : old) }
        return kept + now.filter { item in kept.contains { $0.isSameIcon(as: item) } == false }
    }

    /// Chemin d'une icône dans la barre : l'élément que son app y a mis. C'est lui qui répond à un ordre direct, même caché
    /// derrière la flèche ; celui rangé dans les menus de l'app ne répond que si l'icône est sortie. D'habitude un bouton,
    /// mais pas toujours : Downie met un élément sans type. À défaut, le groupe qui l'entoure.
    public static func iconPath(in root: AXNode, _ item: OverflowItem) -> [Int]? {
        let paths = iconPaths(in: root, item)
        return paths.first { $0.count == 3 } ?? paths.first
    }

    /// Le même, dans chaque copie de la barre où l'icône figure. Toutes ne sont pas à jour en même temps. `screen` : seulement sur cet écran. Un clic
    /// sur un autre y ouvrirait l'app, loin de la liste.
    public static func iconPaths(in root: AXNode, _ item: OverflowItem, on screen: CGRect? = nil) -> [[Int]] {
        windowsToSearch(in: root).filter { w in screen.map { $0.contains(center(of: root.children[w])) } ?? true }.compactMap { w -> [Int]? in
            let groups = root.children[w].children
            let own = groups.indices.filter { isIcon(groups[$0], of: item.pid) }
            guard item.rank < own.count else { return nil }
            let group = own[item.rank]
            let icon = groups[group].children.firstIndex { $0.pid == item.pid && $0.role != "AXApplication" && $0.frame.width > 0 }
            return [w, group] + (icon.map { [$0] } ?? [])
        }
    }

    /// Nom que l'app donne à son icône. Il est parfois plus parlant que celui de l'app : « Météo », pas « WeatherMenu ».
    public static func buttonTitle(in root: AXNode, _ item: OverflowItem) -> String? {
        guard let icon = iconPath(in: root, item).flatMap({ node(at: $0, in: root) }) else { return nil }
        return [icon.title, icon.desc].first { $0.isEmpty == false }
    }

    /// Chemin de l'icône d'une app, quand elle n'a pas de bouton dans la barre.
    /// Jamais un menu de l'app (Fichier, Édition…), rangés dans une barre de menus large.
    public static func pressPath(in root: AXNode, pid: Int32, maxItemWidth: CGFloat = 120) -> [Int]? {
        var result: [Int]?
        func visit(_ n: AXNode, _ path: [Int], _ insideAppMenus: Bool) {
            guard result == nil else { return }
            let inside = insideAppMenus || (n.role == "AXMenuBar" && n.frame.width >= 1000)
            if inside == false, n.pid == pid, n.frame.width > 0, n.frame.width <= maxItemWidth,
               n.role == "AXButton" || n.role == "AXMenuBarItem" {
                result = path
                return
            }
            for (i, c) in n.children.enumerated() { visit(c, path + [i], inside) }
        }
        visit(root, [], false)
        return result
    }

    /// Copies de la barre où chercher une icône, d'abord celles de l'écran choisi.
    private static func windowsToSearch(in root: AXNode) -> [Int] {
        let chosen = bars(in: root)
        return chosen + root.children.indices.filter { root.children[$0].role == "AXWindow" && chosen.contains($0) == false }
    }

    private static func isIcon(_ group: AXNode, of pid: Int32) -> Bool { firstNode(in: group, maxDepth: 2) { $0.pid == pid } != nil }

    /// L'app dont ce groupe porte l'icône, s'il ne s'agit pas d'une icône de macOS (`agent`), ni de la pastille
    /// d'activité, que macOS confie parfois à un autre de ses programmes.
    private static func icon(in group: AXNode, notOf agent: Int32) -> AXNode? {
        guard isPill(group) == false else { return nil }
        return firstNode(in: group, maxDepth: 2) { $0.pid != agent && $0.pid != 0 }
    }

    /// Longueur à donner à notre icône pour qu'elle ne tienne jamais entre l'encoche et ses voisines de droite,
    /// même quand la pastille d'activité n'est pas là. macOS la range alors derrière sa flèche, avec tout ce qui
    /// est à sa gauche. S'il n'y a pas la place pour toutes (`room`), il oublie les plus à gauche. Elles reviennent dès que la nôtre rétrécit.
    /// Nil si même la nôtre, la plus à droite, n'y tiendrait pas.
    public static func stretchedLength(in root: AXNode, ownPID: Int32, ownName: String, notch: ClosedRange<CGFloat>) -> CGFloat? {
        guard let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName) else { return nil }
        let arrow = indicatorPath(in: root).flatMap { node(at: $0, in: root) }
        // Où commence la première icône à notre droite : 7 points séparent la flèche de ce qui la suit.
        let end = isOwnHidden(in: root, ownPID: ownPID, ownName: ownName) ? (arrow?.frame.maxX ?? own.maxX) + 7 : own.maxX
        let length = (end - notch.upperBound - (arrow?.frame.width ?? 18) - 6).rounded(.up)
        return length > 40 && length <= room(in: root, notch) ? length : nil
    }

    /// Place pour les icônes cachées : macOS ne garde que celles qui tiendraient à gauche de l'encoche une fois la flèche
    /// dépliée, à côté du menu Pomme et du nom de l'app, et oublie les autres. Mesuré : il en reste un peu plus.
    private static func room(in root: AXNode, _ notch: ClosedRange<CGFloat>) -> CGFloat {
        notch.lowerBound - (barFrame(in: root)?.minX ?? 0) - 150
    }

    /// Vrai s'il reste à peine la place d'une icône : macOS en a peut-être oublié, et cette lecture serait incomplète.
    public static func isNearlyFull(_ root: AXNode, ownPID: Int32, ownName: String, notch: ClosedRange<CGFloat>) -> Bool {
        let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName)?.width ?? 0
        return widthLeftOfOwn(in: root, ownPID: ownPID, ownName: ownName) + own + 60 > room(in: root, notch)
    }

    /// Largeur des icônes à gauche de la nôtre, cachées ou non. La même que notre icône soit étirée ou pas.
    static func widthLeftOfOwn(in root: AXNode, ownPID: Int32, ownName: String) -> CGFloat {
        guard let m = mainWindowIndex(in: root) else { return 0 }
        let arrow = indicatorPath(in: root).flatMap { node(at: $0, in: root) }
        let limit = max(arrow.flatMap { isExpanded($0) ? nil : $0.frame.minX } ?? 0, ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName)?.minX ?? 0)
        return root.children[m].children.reduce(0) { sum, group in
            guard let app = icon(in: group, notOf: root.pid), app.pid != ownPID, group.frame.minX < limit else { return sum }
            return sum + group.frame.width
        }
    }

    /// Où commence ce que macOS montre à gauche de notre icône, la flèche et les pastilles comprises. Les icônes rangées derrière la flèche, empilées
    /// sous elle, ne comptent pas. À gauche de ce point, il n'y a que les menus de l'app. Nil si on n'y voit rien, ou si notre icône est introuvable.
    public static func firstShown(in root: AXNode, ownPID: Int32, ownName: String) -> CGFloat? {
        guard let m = mainWindowIndex(in: root), let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName) else { return nil }
        let arrow = indicatorPath(in: root).flatMap { node(at: $0, in: root) }?.frame
        return root.children[m].children.map(\.frame).filter { f in
            f.width > 0 && f.maxX <= max(own.maxX, arrow?.maxX ?? 0) && arrow.map { f.minX < $0.minX && f.maxX > $0.minX } != true
        }.map(\.minX).min()
    }

    /// Vrai si notre icône est elle-même rangée derrière la flèche repliée.
    public static func isOwnHidden(in root: AXNode, ownPID: Int32, ownName: String) -> Bool {
        guard let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName),
              let arrow = indicatorPath(in: root).flatMap({ node(at: $0, in: root) }), isExpanded(arrow) == false else { return false }
        return own.minX < arrow.frame.minX
    }

    /// Rangée derrière la flèche, notre icône finit là où la flèche finit. Faux si ce n'est pas le cas : macOS n'a pas encore mis à jour toute
    /// cette copie de la barre. Vrai si notre icône n'est pas rangée : on ne peut rien en dire.
    public static func isSettled(_ root: AXNode, ownPID: Int32, ownName: String) -> Bool {
        guard isOwnHidden(in: root, ownPID: ownPID, ownName: ownName), let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName),
              let arrow = indicatorPath(in: root).flatMap({ node(at: $0, in: root) }) else { return true }
        return abs(own.maxX - arrow.frame.maxX) <= 4
    }

    /// Faux si rien ne la suit de près : quand un écran vient d'être branché, macOS laisse un moment notre icône loin des autres, et cette copie de la
    /// barre peut rester ainsi longtemps.
    public static func isOwnInPlace(in root: AXNode, ownPID: Int32, ownName: String) -> Bool {
        guard let m = mainWindowIndex(in: root), let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName) else { return false }
        let next = root.children[m].children.map(\.frame).filter { $0.width > 0 && $0.minX > own.minX }.map(\.minX).min()
        return next.map { $0 - own.maxX < 40 } ?? true
    }

    private static func isPill(_ group: AXNode) -> Bool {
        firstNode(in: group, maxDepth: 2) { $0.subrole == "AXLiveActivity" || $0.identifier.hasPrefix("live-activity") } != nil
    }

    /// Programmes dont une pastille est affichée, d'après leur identifiant : « live-activity-pill-com.apple.… ».
    public static func pillOwners(in root: AXNode) -> Set<String> {
        let prefix = "live-activity-pill-"
        return Set(root.children.flatMap { $0.children }.compactMap { group in
            firstNode(in: group, maxDepth: 2) { $0.identifier.hasPrefix(prefix) }.map { String($0.identifier.dropFirst(prefix.count)) }
        })
    }

    /// Vrai si macOS montre toutes les icônes sans sa flèche, même la nôtre, étirée, qui passe alors à gauche de l'encoche. C'est
    /// le cas quand l'utilisateur modifie sa barre ou le Centre de contrôle : les positions ne disent alors rien de la place.
    /// À droite de l'encoche, c'est autre chose : des icônes sont parties, et la nôtre doit s'étirer davantage.
    public static func isShowingAll(_ root: AXNode, ownPID: Int32, ownName: String, notch: ClosedRange<CGFloat>) -> Bool {
        guard indicatorPath(in: root) == nil, let own = ownGroupFrame(in: root, ownPID: ownPID, ownName: ownName) else { return false }
        return own.width >= 40 && own.minX < notch.upperBound
    }

    /// Largeur totale des icônes rangées derrière la flèche, sans la nôtre.
    public static func overflowWidth(in root: AXNode, excludingPID: Int32) -> CGFloat {
        guard let m = mainWindowIndex(in: root), let ip = indicatorPath(in: root), let ind = node(at: ip, in: root) else { return 0 }
        return root.children[m].children.reduce(0) { sum, group in
            guard let app = icon(in: group, notOf: root.pid), app.pid != excludingPID, group.frame.minX < ind.frame.minX else { return sum }
            return sum + group.frame.width
        }
    }

    /// Résumé de chaque fenêtre de la barre, de gauche à droite : nom, position et largeur. Pour le journal.
    public static func summary(of root: AXNode) -> [String] {
        root.children.filter { $0.role == "AXWindow" }.map { window in
            window.children.filter { $0.frame.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }.map { group in
                let name: String
                if group.identifier.hasPrefix(indicatorPrefix) {
                    name = isExpanded(group) ? "«" : "»"
                } else if isPill(group) {
                    name = pillOwners(in: AXNode(role: "", children: [AXNode(role: "", children: [group])])).first.map { "pastille de \($0)" } ?? "pastille"
                } else {
                    let app = firstNode(in: group, maxDepth: 2) { $0.role == "AXApplication" || $0.role == "AXButton" }
                    name = app.map { $0.title.isEmpty ? "pid \($0.pid)" : $0.title } ?? (group.children.first?.desc ?? group.role)
                }
                return "\(name) \(Int(group.frame.minX))+\(Int(group.frame.width))"
            }.joined(separator: ", ")
        }
    }

    /// Processus dont une icône figure dans la vraie barre.
    public static func itemPIDs(in root: AXNode) -> Set<Int32> {
        guard let m = mainWindowIndex(in: root) else { return [] }
        return Set(root.children[m].children.compactMap { icon(in: $0, notOf: root.pid)?.pid })
    }

    /// Cadre de notre propre icône dans la vraie barre (repérée par son processus ou son nom).
    public static func ownGroupFrame(in root: AXNode, ownPID: Int32, ownName: String) -> CGRect? {
        mainWindowIndex(in: root).flatMap { ownGroupPath(in: root, window: $0, ownPID: ownPID, ownName: ownName) }.flatMap { node(at: $0, in: root) }?.frame
    }

    /// Copies de la barre où notre icône a la taille attendue, petite ou étirée. Celle d'un autre bureau est parfois en
    /// retard d'une seconde ou plus : ce qu'elle annonce de sa flèche est alors faux.
    public static func windowsUpToDate(in root: AXNode, small: Bool, ownPID: Int32, ownName: String) -> Set<Int> {
        Set(root.children.indices.filter { w in
            guard root.children[w].role == "AXWindow", let path = ownGroupPath(in: root, window: w, ownPID: ownPID, ownName: ownName),
                  let own = node(at: path, in: root) else { return false }
            return (own.frame.width < 30) == small
        })
    }

    /// Chemin de notre propre icône dans l'une des copies de la barre.
    public static func ownGroupPath(in root: AXNode, window m: Int, ownPID: Int32, ownName: String) -> [Int]? {
        let groups = root.children[m].children
        return groups.indices.first { i in
            groups[i].frame.width > 0 && firstNode(in: groups[i], maxDepth: 2) {
                ($0.role == "AXApplication" || $0.role == "AXButton") && ($0.pid == ownPID || $0.title == ownName)
            } != nil
        }.map { [m, $0] }
    }

    /// Vrai si `x` est bien le milieu de notre icône dans l'une des barres. macOS ne nous donne que sa position
    /// sur l'écran actif, qui n'est pas toujours celui où Tidybar agit.
    public static func isOwnMarker(_ x: CGFloat, in root: AXNode, ownPID: Int32, ownName: String, tolerance: CGFloat = 3) -> Bool {
        root.children.contains { window in
            window.role == "AXWindow" && window.children.contains { group in
                group.frame.width > 0 && abs(group.frame.midX - x) <= tolerance && firstNode(in: group, maxDepth: 2) {
                    ($0.role == "AXApplication" || $0.role == "AXButton") && ($0.pid == ownPID || $0.title == ownName)
                } != nil
            }
        }
    }

    /// Où lâcher notre icône pour la placer juste à droite de la flèche :
    /// sur la moitié gauche de la première icône de la vraie barre à droite de la flèche.
    public static func dropPoint(in root: AXNode) -> CGPoint? {
        guard let m = mainWindowIndex(in: root), let ip = indicatorPath(in: root),
              let ind = node(at: ip, in: root) else { return nil }
        let right = root.children[m].children.filter {
            $0.frame.width > 0 && $0.frame.minX > ind.frame.maxX && $0.identifier.hasPrefix(indicatorPrefix) == false
        }
        guard let first = right.min(by: { $0.frame.minX < $1.frame.minX }) else { return nil }
        return CGPoint(x: first.frame.minX + 2, y: first.frame.midY)
    }

    public static func isRightOfIndicator(_ frame: CGRect, in root: AXNode) -> Bool {
        guard let ip = indicatorPath(in: root), let ind = node(at: ip, in: root) else { return true }
        return frame.minX >= ind.frame.maxX - 1
    }

    static func firstNode(in n: AXNode, maxDepth: Int, where match: (AXNode) -> Bool) -> AXNode? {
        if match(n) { return n }
        guard maxDepth > 0 else { return nil }
        for c in n.children {
            if let f = firstNode(in: c, maxDepth: maxDepth - 1, where: match) { return f }
        }
        return nil
    }

    static func firstPath(in n: AXNode, _ path: [Int] = [], where match: (AXNode) -> Bool) -> [Int]? {
        if match(n) { return path }
        for (i, c) in n.children.enumerated() {
            if let p = firstPath(in: c, path + [i], where: match) { return p }
        }
        return nil
    }
}

/// Géométrie du cache posé sur la flèche de macOS.
public enum ArrowCoverGeometry {
    /// Zone à couvrir (coordonnées écran, origine en haut à gauche) : la flèche,
    /// élargie de 2 pt de chaque côté pour masquer son halo, arrondie au point entier.
    /// `bar` : la barre où elle est. Le cache en prend toute la hauteur : un clic tout en haut de l'écran, où le curseur
    /// s'arrête de lui-même, doit atteindre les « … » et non la flèche.
    public static func coverRect(indicator: CGRect, bar: CGRect? = nil, padding: CGFloat = 2) -> CGRect {
        var r = indicator.insetBy(dx: -padding, dy: 0)
        if let bar, bar.contains(CGPoint(x: indicator.midX, y: indicator.midY)) {
            let top = min(r.minY, bar.minY), bottom = max(r.maxY, bar.maxY)
            r = CGRect(x: r.minX, y: top, width: r.width, height: bottom - top)
        }
        let minX = r.minX.rounded(.down), minY = r.minY.rounded(.down)
        return CGRect(x: minX, y: minY, width: r.maxX.rounded(.up) - minX, height: r.maxY.rounded(.up) - minY)
    }

    /// Bord gauche du cache large (`BandCover`) : l'encoche ou, si les menus de l'app la dépassent, juste après eux. Il garde toujours la place des
    /// « … », et n'a que celle-là si on ne sait pas où finissent les menus : mieux vaut laisser voir une icône qu'effacer un menu.
    public static func bandStart(notchEnd: CGFloat, menusEnd: CGFloat?, end: CGFloat) -> CGFloat {
        let smallest = end - 24
        return min(smallest, menusEnd.map { max(notchEnd.rounded(.up), ($0 + 2).rounded(.up)) } ?? smallest)
    }

    /// Cadre CoreGraphics (origine en haut à gauche) → cadre Cocoa (origine en bas à gauche).
    public static func cocoaFrame(fromCG r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Rectangle relatif à l'écran qui le contient (pour la capture du fond d'écran).
    public static func displayLocal(_ r: CGRect, displayOrigin: CGPoint) -> CGRect {
        r.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y)
    }
}

/// Le ressort avec lequel macOS fait glisser les icônes et la flèche, mesuré image par image : il part très vite, dépasse un peu sa place, et y
/// revient lentement.
public enum BarSpring {
    public static let speed = 13.25, damping = 0.85

    /// Part du chemin parcourue au bout de ce temps, en secondes. Plus de 1 : la place est dépassée.
    public static func progress(after time: Double) -> Double {
        guard time > 0 else { return 0 }
        let turn = speed * (1 - damping * damping).squareRoot(), pull = damping * speed
        return 1 - exp(-pull * time) * (cos(turn * time) + pull / turn * sin(turn * time))
    }

    /// Temps au bout duquel ce qui part de `distance` points plus loin reste à moins d'un quart de point de sa place : le cache de la flèche n'en
    /// supporte pas plus.
    public static func settling(_ distance: Double) -> Double {
        let widest = 1 / (1 - damping * damping).squareRoot()
        return max(0, log(abs(distance) * widest / 0.25) / (damping * speed))
    }
}

/// Façons d'ouvrir une icône cachée, de la plus directe à la plus lente.
public enum OpenMethod: String, CaseIterable {
    case press         // ordre direct au bouton de l'app, toujours caché : rien ne bouge
    case revealPress   // sortir l'icône derrière le rideau, puis ordre direct
    case revealClick   // sortir l'icône derrière le rideau, puis vrai clic, curseur caché

    /// Apps dont on connaît déjà la façon, pour ne pas chercher la première fois. Mesuré sur macOS 27.3 :
    /// cachées, elles ne répondent à aucun ordre, et PasteNow ne réagit qu'à un vrai clic.
    public static let known: [String: OpenMethod] = ["app.pastenow.PasteNow": .revealClick, "com.apple.weather.menu": .revealPress]
    /// Apps qui s'allument et s'éteignent d'un clic, sans rien ouvrir, et l'action qui les bascule. Les autres s'apprennent.
    public static let knownSwitches: [String: OpenMethod] = ["com.intelliscapesolutions.caffeine": .revealClick]

    /// Façons à essayer, dans l'ordre : celle qui a déjà marché, ou l'ordre direct pour une app inconnue, puis un vrai
    /// clic, auquel toutes répondent.
    public static func attempts(learned: OpenMethod?) -> [OpenMethod] {
        let first = learned ?? .press
        return first == .revealClick ? [first] : [first, .revealClick]
    }
}
