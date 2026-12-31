import XCTest
@testable import TidybarCore

/// Arbres calqués sur la vraie barre de macOS 27.3 relevée sur le Mac de l'utilisateur,
/// flèche repliée puis dépliée.
final class OverflowModelTests: XCTestCase {
    let agent: Int32 = 1071, tidy: Int32 = 44536, wechat: Int32 = 32060, outlook: Int32 = 41727,
        snip: Int32 = 5075, paste: Int32 = 18983, weather: Int32 = 3824, caffeine: Int32 = 9889

    func r(_ x: CGFloat, _ w: CGFloat, y: CGFloat = 0, h: CGFloat = 33) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
    func appGroup(_ x: CGFloat, _ name: String, _ pid: Int32, w: CGFloat = 28, extras: CGRect? = nil) -> AXNode {
        var kids = [AXNode(role: "AXMenuBar", frame: r(0, 1470), pid: pid,
                           children: [AXNode(role: "AXMenuBarItem", title: "Fichier", frame: r(300, 40), pid: pid)])]
        if let e = extras {
            kids.append(AXNode(role: "AXMenuBar", frame: e, pid: pid,
                               children: [AXNode(role: "AXMenuBarItem", frame: e, pid: pid)]))
        }
        return AXNode(role: "AXGroup", frame: r(x, w), pid: agent,
                      children: [AXNode(role: "AXApplication", title: name, pid: pid, children: kids)])
    }
    func button(_ x: CGFloat, _ pid: Int32, title: String = "", w: CGFloat = 24) -> AXNode {
        AXNode(role: "AXGroup", frame: r(x - 2, w + 4), pid: agent,
               children: [AXNode(role: "AXButton", title: title, frame: r(x, w, y: 4, h: 24), pid: pid)])
    }
    func system(_ x: CGFloat, _ w: CGFloat, _ name: String) -> AXNode {
        AXNode(role: "AXGroup", frame: r(x, w), pid: agent, children: [
            AXNode(role: "AXMenuBarItem", subrole: "AXMenuExtra", desc: name, frame: r(x, w, y: 5, h: 22), pid: agent)])
    }
    func indicator(_ x: CGFloat, expanded: Bool) -> AXNode {
        AXNode(role: "AXButton",
               desc: expanded ? "Masquer les éléments de la barre des menus" : "Afficher les éléments de la barre des menus",
               identifier: expanded ? "menu-bar-overflow-indicator-expanded" : "menu-bar-overflow-indicator",
               frame: r(x, 18, y: 1, h: 30), pid: agent)
    }
    func window(_ kids: [AXNode]) -> AXNode { AXNode(role: "AXWindow", subrole: "AXDialog", frame: r(0, 1470), pid: agent, children: kids) }
    func agentRoot(_ windows: [AXNode]) -> AXNode {
        AXNode(role: "AXApplication", title: "MenuBarAgent", pid: agent, children: windows + [
            AXNode(role: "AXMenuBar", title: "Menu Extras", frame: r(844, 605), pid: agent, children: [indicator(905, expanded: false)])])
    }

    /// Flèche repliée (premier relevé).
    var collapsed: AXNode {
        agentRoot([
            window([appGroup(834, "Tidybar", tidy, extras: r(836, 5002, y: 4, h: 24)), appGroup(834, "WeChat", wechat),
                    appGroup(872, "Outlook", outlook), system(1174, 22, "Son"), appGroup(884, "Snipaste", snip, w: 38),
                    appGroup(900, "PasteNow", paste, w: 22), appGroup(930, "WeatherMenu", weather, w: 68, extras: r(929, 69, y: 4, h: 24)),
                    appGroup(998, "Caffeine", caffeine, w: 46, extras: r(1005, 32, y: 4, h: 24)), indicator(905, expanded: false)]),
            window([button(896, tidy, title: "Tidybar"), button(893, wechat, w: 30), button(896, outlook), button(891, snip),
                    button(899, paste), button(929, weather, title: "Météo", w: 69), appGroup(998, "Caffeine", caffeine, w: 46),
                    indicator(905, expanded: false)]),
        ])
    }
    /// Flèche dépliée (second relevé) : la vraie barre est la 1re fenêtre, flèche « -expanded ».
    var expanded: AXNode {
        agentRoot([
            window([AXNode(role: "AXMenuBarItem", subrole: "AXLiveActivity", desc: "Contournement",
                           identifier: "live-activity-pill-com.apple.accessibility.AXVisualSupportAgent",
                           frame: r(909, 49, y: 4, h: 24), pid: agent),
                    system(1174, 22, "Son"), appGroup(998, "Caffeine", caffeine, w: 46), appGroup(898, "WeatherMenu", weather, w: 68),
                    appGroup(876, "PasteNow", paste, w: 22), appGroup(587, "Snipaste", snip, w: 38), appGroup(559, "Outlook", outlook),
                    appGroup(531, "WeChat", wechat), appGroup(503, "Tidybar", tidy), indicator(973, expanded: true)]),
            window([button(964, tidy, title: "Tidybar"), button(961, wechat, w: 30), button(964, outlook), button(959, snip),
                    button(967, paste), button(921, weather, title: "Météo", w: 69), appGroup(998, "Caffeine", caffeine, w: 46),
                    indicator(973, expanded: false)]),
        ])
    }

    func testVraieBarre_etFleche_repliee() {
        XCTAssertEqual(OverflowModel.mainWindowIndex(in: collapsed), 0)
        let p = OverflowModel.indicatorPath(in: collapsed)
        XCTAssertEqual(p, [0, 8])
        XCTAssertFalse(OverflowModel.isExpanded(OverflowModel.node(at: p ?? [], in: collapsed)!))
    }
    func testFlecheDepliee_priseDansLaVraieBarre_pasLaCopie() {
        let p = OverflowModel.indicatorPath(in: expanded)
        XCTAssertEqual(p, [0, 9])                      // la copie (fenêtre 2) dit « Afficher » : à ignorer
        XCTAssertTrue(OverflowModel.isExpanded(OverflowModel.node(at: p ?? [], in: expanded)!))
    }
    func testEtatParLeTexteSeul() {
        XCTAssertTrue(OverflowModel.isExpanded(AXNode(role: "AXButton", desc: "Hide menu bar items", identifier: "menu-bar-overflow-indicator")))
        XCTAssertFalse(OverflowModel.isExpanded(AXNode(role: "AXButton", desc: "Show menu bar items", identifier: "menu-bar-overflow-indicator")))
    }

    /// Avec un seul bureau, macOS n'a donné que deux noms sur sept, le 30 décembre : cinq apps avaient quitté la liste.
    func testAppSansNom_resteDansLaListe() {
        let root = agentRoot([window([appGroup(834, "Tidybar", tidy), appGroup(872, "", outlook), appGroup(884, "", snip, w: 38), button(890, wechat, title: "Bulle"),
                                      appGroup(900, "PasteNow", paste, w: 22), indicator(905, expanded: false), appGroup(930, "", caffeine)])])
        let items = OverflowModel.hiddenItems(in: root, ownPID: tidy, ownName: "Tidybar", leftOfOwn: false) { [self.outlook: "Outlook", self.wechat: "WeChat"][$0] }
        XCTAssertEqual(items.map(\.name), ["Outlook", "WeChat", "PasteNow"])   // le nom de l'app, pas celui de son dessin. Sans l'app inconnue du système, ni celle que l'on voit déjà
        XCTAssertEqual(items.map(\.pid), [outlook, wechat, paste])
    }

    func hidden(_ root: AXNode, leftOfOwn: Bool = false) -> [OverflowItem] {
        OverflowModel.hiddenItems(in: root, ownPID: tidy, ownName: "Tidybar", leftOfOwn: leftOfOwn)
    }
    func testAppsCachees_flecheRepliee() {
        let items = hidden(collapsed)
        XCTAssertEqual(items.map(\.name), ["WeChat", "Outlook", "Snipaste", "PasteNow"])
        XCTAssertEqual(items.map(\.pid), [wechat, outlook, snip, paste])
    }
    func testSansFleche_rien() {
        var t = collapsed
        t.children = t.children.map { w in var w = w; w.children.removeAll { $0.identifier.hasPrefix(OverflowModel.indicatorPrefix) }; return w }
        XCTAssertEqual(hidden(t), [])
        XCTAssertNil(OverflowModel.dropPoint(in: t))
        XCTAssertTrue(OverflowModel.isRightOfIndicator(r(10, 24), in: t))
    }
    func testSansFenetre_rien() {
        let t = AXNode(role: "AXApplication", pid: agent)
        XCTAssertNil(OverflowModel.mainWindowIndex(in: t))
        XCTAssertEqual(hidden(t), [])
    }

    func testBoutonAPresser() {
        XCTAssertEqual(OverflowModel.pressPath(in: collapsed, pid: wechat), [1, 1, 0])      // bouton de la copie, pas « Fichier »
        XCTAssertEqual(OverflowModel.pressPath(in: collapsed, pid: caffeine), [0, 7, 0, 1, 0]) // icône visible
        XCTAssertNil(OverflowModel.pressPath(in: collapsed, pid: 999))
        XCTAssertNil(OverflowModel.pressPath(in: collapsed, pid: wechat, maxItemWidth: 29))   // bouton de 30 pt
    }

    func testPlacement_flecheDepliee() {
        XCTAssertEqual(OverflowModel.ownGroupFrame(in: expanded, ownPID: tidy, ownName: "Tidybar"), r(503, 28))
        XCTAssertEqual(OverflowModel.ownGroupFrame(in: expanded, ownPID: 1, ownName: "Tidybar"), r(503, 28))   // par le nom
        XCTAssertNil(OverflowModel.ownGroupFrame(in: expanded, ownPID: 1, ownName: "Autre"))
        XCTAssertEqual(OverflowModel.dropPoint(in: expanded), CGPoint(x: 1000, y: 16.5))   // avant Caffeine, après la flèche
        XCTAssertFalse(OverflowModel.isRightOfIndicator(r(503, 28), in: expanded))
        XCTAssertTrue(OverflowModel.isRightOfIndicator(r(990, 28), in: expanded))          // 973 + 18 − 1
        XCTAssertFalse(OverflowModel.isRightOfIndicator(r(989, 28), in: expanded))
    }
    func testPlacement_flecheRepliee() {
        XCTAssertEqual(OverflowModel.ownGroupFrame(in: collapsed, ownPID: tidy, ownName: "Tidybar"), r(834, 28))
        XCTAssertEqual(OverflowModel.dropPoint(in: collapsed), CGPoint(x: 932, y: 16.5))   // avant la Météo
    }
    func testUneBarreParBureau_touteslesFleches() {
        // Relevé réel : bureau 1 déplié, bureau 2 replié. C'est ce qui faisait déplier le mauvais bureau.
        XCTAssertEqual(OverflowModel.arrowsToPress(in: expanded, toExpand: true), [[1, 7]])
        XCTAssertEqual(OverflowModel.arrowsToPress(in: expanded, toExpand: false), [[0, 9]])
        // Les deux repliés : tout déplier, rien à replier. La copie « Menu Extras » n'est jamais pressée.
        XCTAssertEqual(OverflowModel.arrowsToPress(in: collapsed, toExpand: true), [[0, 8], [1, 7]])
        XCTAssertEqual(OverflowModel.arrowsToPress(in: collapsed, toExpand: false), [])
        // Un bureau sans flèche (rien ne déborde), puis aucune fenêtre.
        XCTAssertEqual(OverflowModel.arrowsToPress(in: agentRoot([window([]), window([indicator(905, expanded: false)])]), toExpand: true), [[1, 0]])
        XCTAssertEqual(OverflowModel.arrowsToPress(in: AXNode(role: "AXApplication"), toExpand: true), [])
        // Replier là où on a déplié, même si une copie annonce encore l'ancien état.
        XCTAssertEqual(OverflowModel.arrows(in: collapsed, windows: [0, 1]), [[0, 8], [1, 7]])
        XCTAssertEqual(OverflowModel.arrows(in: collapsed, windows: [1, 9]), [[1, 7]])
        // Copie à jour : croire ce qu'elle annonce, macOS a pu replier la flèche. En retard : ce que Tidybar y a fait.
        XCTAssertEqual(OverflowModel.arrowsToFold(in: collapsed, unfolded: [0, 1], upToDate: [0, 1]), [])
        XCTAssertEqual(OverflowModel.arrowsToFold(in: collapsed, unfolded: [0, 1], upToDate: [0]), [[1, 7]])
        XCTAssertEqual(OverflowModel.arrowsToFold(in: collapsed, unfolded: [], upToDate: []), [])
        // Une copie en retard montre notre icône à son ancienne taille : ne pas croire ce qu'elle dit de sa flèche.
        let late = agentRoot([small.children[0], stretched.children[0]])
        XCTAssertEqual(OverflowModel.windowsUpToDate(in: late, small: true, ownPID: tidy, ownName: "Tidybar"), [0])
        XCTAssertEqual(OverflowModel.windowsUpToDate(in: late, small: false, ownPID: tidy, ownName: "Tidybar"), [1])
    }
    func testLargeurRangee() {
        XCTAssertEqual(OverflowModel.overflowWidth(in: collapsed, excludingPID: tidy), 28 + 28 + 38 + 22)            // WeChat, Outlook, Snipaste, PasteNow
        XCTAssertEqual(OverflowModel.overflowWidth(in: expanded, excludingPID: tidy), 28 + 28 + 38 + 22 + 68)        // + Météo
        XCTAssertEqual(OverflowModel.overflowWidth(in: agentRoot([window([indicator(905, expanded: false)])]), excludingPID: tidy), 0)
        XCTAssertEqual(OverflowModel.overflowWidth(in: AXNode(role: "AXApplication"), excludingPID: tidy), 0)
    }
    func testAppsPresentes_etMethodes() {
        XCTAssertEqual(OverflowModel.itemPIDs(in: collapsed), [tidy, wechat, outlook, snip, paste, weather, caffeine])
        XCTAssertEqual(OverflowModel.itemPIDs(in: AXNode(role: "AXApplication")), [])
        XCTAssertEqual(OpenMethod.attempts(learned: nil), [.press, .revealClick])   // l'ordre direct, puis un vrai clic
        XCTAssertEqual(OpenMethod.attempts(learned: .press), [.press, .revealClick])             // une app peut changer d'avis
        XCTAssertEqual(OpenMethod.attempts(learned: .revealPress), [.revealPress, .revealClick])
        XCTAssertEqual(OpenMethod.attempts(learned: .revealClick), [.revealClick])
    }

    func testRepliee_seuleLaVraieBarreCompte() {
        XCTAssertTrue(OverflowModel.isCollapsed(collapsed))
        XCTAssertFalse(OverflowModel.isCollapsed(expanded))
        // Relevé réel : flèche restée dépliée sur l'autre bureau. La liste doit quand même se lire.
        var other = collapsed
        other.children[1].children[7] = indicator(905, expanded: true)
        XCTAssertTrue(OverflowModel.isCollapsed(other))
        XCTAssertTrue(OverflowModel.isCollapsed(AXNode(role: "AXApplication")))   // pas de flèche
    }
    /// Relevé réel : Studio Display au-dessus du Mac, en (−572, −1440). Rien n'y déborde, donc pas de flèche.
    func externe(arrow: Bool = false) -> AXNode {
        var kids = [appGroup(1333, "Claude", 46431), appGroup(1363, "Outlook", outlook), appGroup(1391, "Snipaste", snip, w: 38),
                    appGroup(1429, "PasteNow", paste, w: 22), appGroup(1451, "WeatherMenu", weather, w: 68), appGroup(1519, "Tidybar", tidy, w: 7),
                    appGroup(1526, "Caffeine", caffeine, w: 46), appGroup(1572, "AdGuard", 3831, w: 40), appGroup(1612, "WeChat", wechat)]
        if arrow { kids.append(indicator(1300, expanded: false)) }
        return AXNode(role: "AXWindow", frame: CGRect(x: -572, y: -1440, width: 2560, height: 30), pid: agent, children: kids)
    }
    func moved(_ n: AXNode, _ dx: CGFloat, _ dy: CGFloat) -> AXNode {
        var n = n
        n.frame = n.frame.offsetBy(dx: dx, dy: dy)
        n.children = n.children.map { moved($0, dx, dy) }
        return n
    }
    func testEcranExterne_laVraieBarreResteCelleDuMac() {
        for place in [0, 2] { for arrow in [false, true] {   // avant ou après celles du Mac
            var root = collapsed
            root.children.insert(externe(arrow: arrow), at: place)
            let main = place == 0 ? 1 : 0
            XCTAssertEqual(OverflowModel.mainWindowIndex(in: root), main)
            XCTAssertEqual(OverflowModel.barFrame(in: root), r(0, 1470))
            XCTAssertEqual(hidden(root).map(\.name), ["WeChat", "Outlook", "Snipaste", "PasteNow"])
            XCTAssertEqual(OverflowModel.arrowsToPress(in: root, toExpand: true), [[main, 8], [main + 1, 7]])   // jamais celle de l'autre écran
        } }
    }
    func testEcranPrincipalSansFleche_onAgitSurLeMac() {
        // Relevé réel : un grand écran sans encoche, écran principal ; le Mac est à sa droite, en (1280, 67).
        var main = moved(externe(), 572 - 700, 1440)
        main.frame = r(0, 1280, h: 30)
        let mac = collapsed.children.filter { $0.role == "AXWindow" }.map { moved($0, 1280, 67) }
        let root = AXNode(role: "AXApplication", pid: agent, children: [main, mac[1]])   // le Mac n'y a que des boutons sans nom
        XCTAssertEqual(OverflowModel.barFrame(in: root), CGRect(x: 1280, y: 67, width: 1470, height: 33))
        XCTAssertEqual(Set(hidden(root).map(\.name)), ["WeChat", "Outlook", "Snipaste", "PasteNow"])
        XCTAssertEqual(OverflowModel.arrowsToPress(in: root, toExpand: true), [[1, 7]])
        XCTAssertEqual(OverflowModel.iconPath(in: root, OverflowItem(name: "", pid: weather)), [1, 5, 0])   // l'icône du Mac d'abord
        // Pour un clic, celle de l'écran dont l'utilisateur se sert : l'app s'ouvrirait sur l'autre, loin de la liste.
        let chat = OverflowItem(name: "", pid: wechat)
        XCTAssertEqual(OverflowModel.iconPaths(in: root, chat).map { $0[0] }, [1, 0])
        XCTAssertEqual(OverflowModel.iconPaths(in: root, chat, on: CGRect(x: 1280, y: 67, width: 1470, height: 956)).map { $0[0] }, [1])
        XCTAssertEqual(OverflowModel.iconPaths(in: root, chat, on: CGRect(x: 0, y: 0, width: 1280, height: 960)).map { $0[0] }, [0])
        // Quelque chose déborde aussi sur l'écran principal : c'est lui qui compte.
        var both = root
        both.children[0].children.append(indicator(1100, expanded: true))
        XCTAssertEqual(OverflowModel.barFrame(in: both), r(0, 1280, h: 30))
        XCTAssertEqual(OverflowModel.arrowsToPress(in: both, toExpand: true), [])
        both.children[1].children[7] = moved(indicator(905, expanded: true), 1280, 67)
        XCTAssertEqual(OverflowModel.arrowsToPress(in: both, toExpand: false).count, 2)   // tout replier, partout
    }
    func testEncoche_onAgitToujoursSurLEcranDuMac() {
        // Notre icône garde sa taille quand un écran sans encoche est branché : parfois rien ne déborde, ou seulement là-bas.
        for arrows in [(false, false), (false, true), (true, true)] {
            var root = collapsed
            if arrows.0 == false { root.children = root.children.map { w in var w = w; w.children.removeAll { $0.identifier.hasPrefix(OverflowModel.indicatorPrefix) }; return w } }
            for i in root.children.indices where root.children[i].role == "AXWindow" { root.children[i].hasNotch = true }
            root.children = root.children.map { moved($0, 2560, 67) }   // le Mac n'est pas l'écran principal
            var other = moved(externe(arrow: arrows.1), 572, 1440)
            other.frame = r(0, 2560, h: 30)
            root.children.insert(other, at: 0)
            XCTAssertEqual(OverflowModel.barFrame(in: root)?.minX, 2560)
            XCTAssertEqual(OverflowModel.mainWindowIndex(in: root), 1)
        }
    }
    func testSousLeCacheLarge_ceQuiEstVraimentDansLaBarre() {
        // Relevé réel du 25 décembre : notre icône n'est pas étirée, quelques icônes tiennent à sa gauche, les autres sont empilées sous la flèche.
        let root = agentRoot([window([appGroup(846, "WeatherMenu", weather, w: 66), appGroup(874, "Snipaste", snip, w: 38), indicator(895, expanded: false),
                                      appGroup(920, "WeChat", wechat), appGroup(948, "Outlook", outlook), appGroup(976, "PasteNow", paste, w: 22),
                                      appGroup(1025, "Tidybar", tidy), appGroup(1053, "Caffeine", caffeine, w: 46)])])
        func place(_ pid: Int32) -> CGRect? { OverflowModel.shownFrame(of: OverflowItem(name: "", pid: pid), in: root) }
        XCTAssertEqual(place(paste), r(976, 22))
        XCTAssertNil(place(weather))          // derrière la flèche
        XCTAssertNil(place(999))
        XCTAssertEqual(OverflowModel.firstShown(in: root, ownPID: tidy, ownName: "Tidybar"), 895)
        XCTAssertEqual(hidden(root, leftOfOwn: true).count, 5)
        // Longs menus : notre icône est elle aussi derrière la flèche, et on ne voit qu'elle.
        let long = agentRoot([window([appGroup(1019, "WeatherMenu", weather, w: 66), appGroup(1057, "Tidybar", tidy), appGroup(1063, "PasteNow", paste, w: 22),
                                      indicator(1068, expanded: false), appGroup(1093, "Caffeine", caffeine, w: 46)])])
        XCTAssertEqual(OverflowModel.firstShown(in: long, ownPID: tidy, ownName: "Tidybar"), 1068)
        // Une pastille, à gauche de la flèche, n'est pas empilée : elle compte.
        var pill = root
        pill.children[0].children.append(AXNode(role: "AXGroup", identifier: "live-activity-pill-x", frame: r(840, 46), pid: agent))
        XCTAssertEqual(OverflowModel.firstShown(in: pill, ownPID: tidy, ownName: "Tidybar"), 840)
    }
    func testNotreIcone_pasEncorePosee() {
        // Relevé réel, juste après avoir branché un écran : la nôtre a rétréci sur place, loin des autres.
        func bar(_ x: CGFloat) -> AXNode { agentRoot([window([appGroup(x, "Tidybar", tidy, w: 7), indicator(2303, expanded: false), appGroup(2335, "Caffeine", caffeine, w: 30)])]) }
        func ok(_ root: AXNode) -> Bool { OverflowModel.isOwnInPlace(in: root, ownPID: tidy, ownName: "Tidybar") }
        XCTAssertFalse(ok(bar(2114)))
        XCTAssertTrue(ok(bar(2323)))
        XCTAssertTrue(ok(bar(2400)))   // rien à sa droite
        XCTAssertFalse(ok(agentRoot([window([indicator(1068, expanded: false)])])))
    }
    func testNomsPrisDansToutesLesCopies() {
        // La copie du bureau à l'écran ne donne pas toujours les noms des apps : les autres les ont.
        let copies = OverflowModel.copies(of: collapsed)
        func names(_ copy: AXNode, _ whole: AXNode?) -> Set<String> {
            Set(OverflowModel.hiddenItems(in: copy, of: whole, ownPID: tidy, ownName: "Tidybar", leftOfOwn: false).map(\.name))
        }
        XCTAssertEqual(names(copies[1], collapsed), ["WeChat", "Outlook", "Snipaste", "PasteNow"])
        XCTAssertNotEqual(names(copies[1], nil), ["WeChat", "Outlook", "Snipaste", "PasteNow"])
    }
    func testPanneauDeMacOS_jamaisPrisPourUneBarre() {
        // Relevé réel : le panneau du son est aussi une fenêtre de MenuBarAgent.
        var root = collapsed
        root.children.insert(AXNode(role: "AXWindow", frame: CGRect(x: 1002, y: 33, width: 367, height: 300), pid: agent), at: 0)
        XCTAssertEqual(OverflowModel.mainWindowIndex(in: root), 1)
        XCTAssertEqual(OverflowModel.arrowsToPress(in: root, toExpand: true), [[1, 8], [2, 7]])
    }
    func testRepere_valableSurNImporteQuelEcran() {
        func ok(_ x: CGFloat) -> Bool { OverflowModel.isOwnMarker(x, in: two, ownPID: tidy, ownName: "Tidybar") }
        var two = collapsed
        two.children.append(externe())
        XCTAssertTrue(ok(1522))    // écran externe actif : 1519 + 3,5
        XCTAssertTrue(ok(848))     // écran du Mac actif
        XCTAssertFalse(ok(1200))   // nulle part : position périmée
        XCTAssertFalse(OverflowModel.isOwnMarker(1522, in: two, ownPID: 1, ownName: "Autre"))
    }
    func testResume_pourLeJournal() {
        let lines = OverflowModel.summary(of: expanded)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("Tidybar 503+28, WeChat 531+28, Outlook 559+28, Snipaste 587+38, PasteNow 876+22"))
        XCTAssertTrue(lines[0].contains("pastille de com.apple.accessibility.AXVisualSupportAgent 909+49, « 973+18"))
        XCTAssertTrue(lines[1].contains("Météo 919+73") && lines[1].contains("» 973+18") && lines[1].contains("pid \(paste)"))
    }

    /// Relevé réel du 24 décembre, notre icône réduite à 1 point : Météo a la place de se montrer.
    var small: AXNode {
        agentRoot([window([appGroup(888, "Snipaste", snip, w: 38), appGroup(898, "Outlook", outlook), appGroup(904, "PasteNow", paste, w: 22),
                           appGroup(934, "WeatherMenu", weather, w: 67), appGroup(1001, "Tidybar", tidy, w: 7),
                           appGroup(1008, "Caffeine", caffeine, w: 46), indicator(909, expanded: false)])])
    }
    /// Le même, notre icône étirée : elle ne tient plus, et tout ce qui est à sa gauche est rangé avec elle.
    var stretched: AXNode {
        agentRoot([window([appGroup(810, "Tidybar", tidy, w: 190), appGroup(933, "WeatherMenu", weather, w: 67), appGroup(962, "Snipaste", snip, w: 38),
                           appGroup(972, "Outlook", outlook), appGroup(978, "PasteNow", paste, w: 22), appGroup(1008, "Caffeine", caffeine, w: 46),
                           indicator(983, expanded: false)])])
    }
    func testIconeEtiree_memeLargeurAvantEtApres() {
        func length(_ root: AXNode, _ edge: CGFloat = 824) -> CGFloat? {
            OverflowModel.stretchedLength(in: root, ownPID: tidy, ownName: "Tidybar", notch: 645...edge)
        }
        // Avec sa marge et la flèche, plus large que les 184 points entre l'encoche et Caffeine : elle ne tient jamais.
        XCTAssertEqual(length(small), 160)
        XCTAssertEqual(length(stretched), 160)
        XCTAssertNil(length(small, 960))                       // presque pas de place : inutile de s'étirer
        // Beaucoup d'icônes à cacher : macOS en oublie, mais jamais la nôtre. Même réponse avant et après, pour ne pas alterner sans fin.
        for root in [small, stretched] {
            var more = root
            more.children[0].children += (0..<20).map { appGroup(972, "App \($0)", 900 + Int32($0)) }
            XCTAssertEqual(length(more), 160)
        }
        // À gauche de l'encoche, même la nôtre ne tiendrait pas toute seule.
        XCTAssertNil(OverflowModel.stretchedLength(in: small, ownPID: tidy, ownName: "Tidybar", notch: 300...824))
        // Presque plein : macOS a pu oublier des icônes.
        func isFull(_ root: AXNode, _ n: Int) -> Bool {
            var more = root
            more.children[0].children += (0..<n).map { appGroup(972, "App \($0)", 900 + Int32($0)) }
            return OverflowModel.isNearlyFull(more, ownPID: tidy, ownName: "Tidybar", notch: 645...824)
        }
        XCTAssertFalse(isFull(small, 0)); XCTAssertFalse(isFull(stretched, 0))
        XCTAssertFalse(isFull(small, 6)); XCTAssertTrue(isFull(stretched, 6)); XCTAssertTrue(isFull(small, 12))
        XCTAssertNil(length(AXNode(role: "AXApplication")))    // notre icône est introuvable
        XCTAssertFalse(OverflowModel.isOwnHidden(in: small, ownPID: tidy, ownName: "Tidybar"))
        XCTAssertTrue(OverflowModel.isOwnHidden(in: stretched, ownPID: tidy, ownName: "Tidybar"))
        XCTAssertFalse(OverflowModel.isOwnHidden(in: expanded, ownPID: tidy, ownName: "Tidybar"))
        // Copie à moitié à jour : notre icône est déjà rangée, mais la flèche est encore 7 points trop à gauche (vu le 25 décembre).
        var stale = stretched
        stale.children[0].children[5] = indicator(976, expanded: false)
        func isSettled(_ root: AXNode) -> Bool { OverflowModel.isSettled(root, ownPID: tidy, ownName: "Tidybar") }
        XCTAssertTrue(isSettled(stretched)); XCTAssertTrue(isSettled(small)); XCTAssertTrue(isSettled(expanded))
        XCTAssertFalse(isSettled(stale))
    }
    /// Deux bureaux : dans l'un, les longs menus de l'app poussent une icône de plus derrière la flèche (vu le 25 décembre). Le cache doit
    /// suivre celui qui est à l'écran, pas le premier.
    func testDeuxBureaux_laFlecheDeCeluiQuiEstALEcran() {
        var both = stretched
        both.children.insert(window([appGroup(850, "Tidybar", tidy, w: 190), appGroup(1002, "Snipaste", snip, w: 38), indicator(1023, expanded: false)]), at: 1)
        func arrow(ownAt x: CGFloat) -> CGFloat? {
            OverflowModel.onScreen(both, ownAt: x, ownPID: tidy, ownName: "Tidybar").flatMap { OverflowModel.arrowFrame(in: $0)?.minX }
        }
        XCTAssertEqual(OverflowModel.arrowFrame(in: both)?.minX, 983)
        XCTAssertEqual(arrow(ownAt: 905), 983)    // premier bureau
        XCTAssertEqual(arrow(ownAt: 945), 1023)   // second bureau
        XCTAssertNil(arrow(ownAt: 700))           // aucune copie à jour
        XCTAssertEqual(OverflowModel.copies(of: both).count, 2)
        // Un second écran, sans flèche, où se trouve notre icône : ce n'est pas là qu'il faut agir.
        var twoScreens = both
        var outside = window([appGroup(2400, "Tidybar", tidy)])
        outside.frame.origin.x = 1470
        twoScreens.children.insert(outside, at: 0)
        XCTAssertEqual(OverflowModel.copies(of: twoScreens).count, 2)
        XCTAssertNil(OverflowModel.onScreen(twoScreens, ownAt: 2414, ownPID: tidy, ownName: "Tidybar"))
        XCTAssertTrue(OverflowModel.isOwnMarker(2414, in: twoScreens, ownPID: tidy, ownName: "Tidybar"))
    }
    func testListe_meteoToujoursDedans() {
        XCTAssertEqual(hidden(small).map(\.name), ["Snipaste", "Outlook", "PasteNow"])                                  // cachées par macOS
        XCTAssertEqual(hidden(small, leftOfOwn: true).map(\.name), ["Snipaste", "Outlook", "PasteNow", "WeatherMenu"])   // et Météo, ressortie
        XCTAssertEqual(Set(hidden(stretched, leftOfOwn: true).map(\.name)), ["Snipaste", "Outlook", "PasteNow", "WeatherMenu"])
        var unfolded = small
        unfolded.children[0].children[6] = indicator(909, expanded: true)
        XCTAssertEqual(hidden(unfolded, leftOfOwn: true).count, 4)   // flèche dépliée : la liste se lit quand même
        XCTAssertEqual(hidden(unfolded), [])
    }
    func testListe_ordreStable_etRienNeSePerd() {
        func items(_ names: String...) -> [OverflowItem] { names.map { OverflowItem(name: $0, pid: Int32($0.unicodeScalars.first!.value)) } }
        let known = items("A", "B", "C")
        XCTAssertEqual(OverflowModel.merge(known: known, now: items("C", "A", "D", "B"), complete: true), items("A", "B", "C", "D"))
        XCTAssertEqual(OverflowModel.merge(known: known, now: items("C", "A"), complete: false), known)            // macOS a oublié B, faute de place
        XCTAssertEqual(OverflowModel.merge(known: known, now: items("C", "A"), complete: true), items("A", "C"))   // B n'a plus d'icône
        XCTAssertEqual(OverflowModel.merge(known: [], now: known, complete: false), known)
    }
    /// Icône glissée à droite avec ⌘ : elle est dans la barre, donc plus dans la liste.
    func testListe_iconeDevenueVisible_sEnVa() {
        let moved = OverflowItem(name: "Caffeine", pid: caffeine), others = hidden(stretched, leftOfOwn: true)
        func isVisible(_ item: OverflowItem) -> Bool { OverflowModel.isVisible(item, in: stretched, ownPID: tidy, ownName: "Tidybar", leftOfOwn: true) }
        XCTAssertEqual((others + [moved]).filter(isVisible), [moved])
        XCTAssertEqual(OverflowModel.merge(known: others + [moved], now: others, complete: false, isVisible: isVisible), others)
        XCTAssertEqual(OverflowModel.merge(known: others + [moved], now: others, complete: false), others + [moved])   // sans le savoir, on garde
        XCTAssertFalse(isVisible(OverflowItem(name: "Oubliée", pid: 999)))                                            // pas dans la barre
    }
    func testOrdreDirect_auBoutonDeLApp() {
        func path(_ pid: Int32, _ rank: Int = 0) -> [Int]? { OverflowModel.iconPath(in: collapsed, OverflowItem(name: "", pid: pid, rank: rank)) }
        func title(_ pid: Int32) -> String? { OverflowModel.buttonTitle(in: collapsed, OverflowItem(name: "", pid: pid)) }
        XCTAssertEqual(path(outlook), [1, 2, 0])
        XCTAssertEqual(path(weather), [1, 5, 0])   // le bouton, pas l'élément de menu de la 1re fenêtre
        XCTAssertEqual(path(caffeine), [0, 7])     // pas d'élément à elle dans ce relevé : son groupe
        XCTAssertNil(path(999))
        XCTAssertNil(path(outlook, 1))             // une seule icône
        XCTAssertEqual(title(weather), "Météo")
        XCTAssertNil(title(outlook))               // sans nom : garder celui de l'app
    }
    /// Relevé réel : l'icône de Downie n'est pas un bouton, mais un élément sans type.
    func testIconeSansType() {
        let downie = AXNode(role: "AXGroup", frame: r(972, 28), pid: agent, children: [AXNode(role: "AXUnknown", frame: r(975, 22), pid: 57543)])
        let root = agentRoot([window([appGroup(972, "Downie 4", 57543), indicator(983, expanded: false)]), window([downie, indicator(983, expanded: false)])])
        XCTAssertEqual(hidden(root).map(\.name), ["Downie 4"])
        XCTAssertEqual(OverflowModel.iconPath(in: root, hidden(root)[0]), [1, 0, 0])
    }
    /// Une app à plusieurs icônes, comme un moniteur système : une ligne pour chacune.
    func testPlusieursIcones_uneLigneChacune() {
        func root(_ a: String, _ b: String) -> AXNode {
            agentRoot([window([appGroup(972, "Stats", 700), appGroup(972, "Stats", 700), appGroup(978, "PasteNow", paste, w: 22), indicator(983, expanded: false)]),
                       window([button(974, 700, title: a), button(974, 700, title: b), button(980, paste, w: 18), indicator(983, expanded: false)])])
        }
        XCTAssertEqual(hidden(root("", "")).map(\.name), ["Stats (1)", "Stats (2)", "PasteNow"])
        XCTAssertEqual(hidden(root("Stats", "Stats")).map(\.name), ["Stats (1)", "Stats (2)", "PasteNow"])   // même nom : un numéro
        let named = hidden(root("Processeur", "Mémoire"))
        XCTAssertEqual(named.map(\.name), ["Stats – Processeur", "Stats – Mémoire", "PasteNow"])
        XCTAssertEqual(named.map(\.rank), [0, 1, 0])
        XCTAssertEqual(OverflowModel.iconPath(in: root("", ""), named[1]), [1, 1, 0])   // la seconde, pas la première
        XCTAssertEqual(OverflowModel.merge(known: named, now: named, complete: false), named)
    }
    /// La pastille d'activité n'est pas une app, même quand macOS la confie à un autre de ses programmes.
    func testPastille_jamaisDansLaListe() {
        let pill = AXNode(role: "AXGroup", subrole: "AXLiveActivity", frame: r(919, 49), pid: agent,
                          children: [AXNode(role: "AXApplication", title: "AXVisualSupportAgent", pid: 555)])
        let root = agentRoot([window([pill, appGroup(978, "PasteNow", paste, w: 22), indicator(983, expanded: false)])])
        XCTAssertEqual(hidden(root).map(\.name), ["PasteNow"])
        XCTAssertEqual(OverflowModel.itemPIDs(in: root), [paste])
    }

    /// Relevé réel : la pastille appartient à macOS, et son identifiant nomme le programme qui l'affiche. Une app dont l'icône
    /// contient une pastille plus bas dans l'arbre n'est pas une icône non plus.
    func testPastille_reconnueEnProfondeur_etSonProgramme() {
        let pill = AXNode(role: "AXMenuBarItem", subrole: "AXLiveActivity", desc: "Contournement des protections système et des apps",
                          identifier: "live-activity-pill-com.apple.accessibility.AXVisualSupportAgent", frame: r(922, 46), pid: agent)
        let wrapped = AXNode(role: "AXGroup", frame: r(922, 46), pid: agent,
                             children: [AXNode(role: "AXApplication", title: "AXVisualSupportAgent", pid: 1061, children: [pill])])
        for shape in [pill, wrapped] {
            let root = agentRoot([window([shape, appGroup(978, "PasteNow", paste, w: 22), indicator(983, expanded: false)])])
            XCTAssertEqual(hidden(root).map(\.name), ["PasteNow"])
            XCTAssertEqual(OverflowModel.pillOwners(in: root), ["com.apple.accessibility.AXVisualSupportAgent"])
        }
        XCTAssertEqual(OverflowModel.pillOwners(in: collapsed), [])
    }
    /// L'utilisateur modifie sa barre : macOS sort tout et retire sa flèche. Notre icône doit alors rester comme elle est,
    /// sinon elle s'étire et rétrécit sans fin.
    func testBarreEnModification_neRienChanger() {
        func showing(at x: CGFloat, _ width: CGFloat, arrow: Bool) -> Bool {
            let icons = [appGroup(300, "PasteNow", paste, w: 22), appGroup(x, "Tidybar", tidy, w: width), appGroup(960, "Caffeine", caffeine, w: 46)]
            let root = agentRoot([window(icons + (arrow ? [indicator(935, expanded: false)] : []))])
            var bare = root
            bare.children.removeAll { $0.role == "AXMenuBar" }   // la copie de la flèche, dans les extras
            return OverflowModel.isShowingAll(bare, ownPID: tidy, ownName: "Tidybar", notch: 640...830)
        }
        XCTAssertTrue(showing(at: 420, 206, arrow: false))    // étirée, et pourtant montrée à gauche de l'encoche
        XCTAssertFalse(showing(at: 720, 206, arrow: true))    // cas normal : elle est rangée derrière la flèche
        XCTAssertFalse(showing(at: 840, 112, arrow: false))   // des icônes sont parties : elle tient, et doit s'étirer davantage
        XCTAssertFalse(showing(at: 953, 7, arrow: false))     // petite, et rien ne déborde : elle doit pouvoir s'étirer
    }

    func testOrdreAlphabetique() {
        func sorted(_ names: String...) -> [String] { OverflowModel.alphabetical(names.enumerated().map { OverflowItem(name: $1, pid: Int32($0)) }).map { $0.name } }
        XCTAssertEqual(sorted("WeChat", "Snipaste", "Météo", "Claude", "caffeine", "PasteNow", "Outlook"),
                       ["caffeine", "Claude", "Météo", "Outlook", "PasteNow", "Snipaste", "WeChat"])
        XCTAssertEqual(sorted("Zoom", "Éditeur", "Dropbox", "eudic"), ["Dropbox", "Éditeur", "eudic", "Zoom"])   // É est un E
        XCTAssertEqual(sorted("App 10", "App 2", "App"), ["App", "App 2", "App 10"])
        XCTAssertEqual(sorted("微信", "Xnip"), ["Xnip", "微信"])
        let twins = [OverflowItem(name: "Même", pid: 2), OverflowItem(name: "Même", pid: 1)]
        XCTAssertEqual(OverflowModel.alphabetical(twins), twins)
        XCTAssertEqual(OverflowModel.alphabetical([]), [])
    }

    func testCheminInvalide() {
        XCTAssertNil(OverflowModel.node(at: [9], in: collapsed))
        XCTAssertNil(OverflowModel.node(at: [-1], in: collapsed))
        XCTAssertEqual(OverflowModel.node(at: [], in: collapsed)?.title, "MenuBarAgent")
    }
}
