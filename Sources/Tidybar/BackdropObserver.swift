#if os(macOS)
import AppKit

/// Dit quand ce qui se trouve derrière la barre des menus change, et quand Mission Control la remplace.
///
/// macOS 27 n'envoie plus les signaux d'accessibilité du Dock. Son serveur de fenêtres annonce encore chaque changement,
/// dès la première image de l'animation, mais sans dire lequel : les fenêtres du système à l'écran le disent. Ces numéros
/// d'annonce et ces noms ne sont pas documentés. S'ils changent un jour, le cache vivant suivra quand même la barre, et macOS
/// masquera le cache figé dans Mission Control, un peu tard.
final class BackdropObserver {
    /// Mission Control (F3) efface la barre, la remplace ou la rend, ou « Afficher le bureau » l'assombrit ou l'éclaircit.
    /// On ne sait pas distinguer Mission Control ouvert d'un geste retenu à mi-course, où la barre se voit encore.
    private(set) var isActive = false
    /// Vrai si la barre s'efface. Faux dès qu'elle revient, et quand elle est seulement assombrie, pour « Afficher le bureau ».
    private(set) var fadesBar = false
    var onChange: () -> Void = {}
    /// Une barre se cache ou revient (`hidesBar`), par exemple en plein écran.
    var onBar: () -> Void = {}
    /// Le fond d'écran n'est plus le même.
    var onWallpaper: () -> Void = {}
    /// Un bureau vient d'être supprimé : fin d'un plein écran, ou vignette fermée dans Mission Control.
    var onDesktopGone: () -> Void = {}

    private var sawShield = false             // Mission Control est là, ou y a été depuis que sa barre des bureaux est là
    private var isOpen = false                // et a fini de s'ouvrir
    private var bars: [CGFloat: Bool] = [:]   // haut de chaque écran, et si sa barre y est cachée
    private var fullScreens = Set<CGDirectDisplayID>()   // écrans qui montrent un plein écran, ou vont le montrer
    private var wallpaper = Set<Int>()
    private var announcedAt = Date.distantPast
    private var turn = 0
    private var isListening = false

    /// Autre programme au premier plan, puis fenêtres du système qui arrivent et qui partent, puis bureau supprimé.
    private static let announcements: [UInt32] = [1508, 1325, 1326, desktopGone]
    private static let desktopGone: UInt32 = 1328

    func start() {
        typealias Connection = @convention(c) () -> Int32
        typealias Callback = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
        typealias Register = @convention(c) (Int32, Callback, UInt32, UnsafeMutableRawPointer?) -> Int32
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)   // toutes les bibliothèques déjà chargées
        guard isListening == false, let connection = dlsym(anywhere, "CGSMainConnectionID"),
              let register = dlsym(anywhere, "SLSRegisterConnectionNotifyProc") else { return }
        isListening = true
        let mine = unsafeBitCast(connection, to: Connection.self)()
        for number in Self.announcements {
            _ = unsafeBitCast(register, to: Register.self)(mine, { number, _, _, context, _ in
                guard let context else { return }
                let observer = Unmanaged<BackdropObserver>.fromOpaque(context).takeUnretainedValue()
                if number == BackdropObserver.desktopGone { observer.onDesktopGone() }
                observer.announced()
            }, number, Unmanaged.passUnretained(self).toOpaque())
        }
        announced()
    }

    /// Les annonces arrivent par rafales : ne regarder qu'une fois pour toutes celles déjà reçues.
    private func announced() {
        announcedAt = Date()
        turn += 1
        let mine = turn
        DispatchQueue.main.async { [weak self] in self?.look(mine) }
    }

    /// La fin d'un effet n'est pas toujours annoncée : la guetter, de près juste après une annonce, tant qu'il est à l'écran.
    private func look(_ mine: Int) {
        guard mine == turn else { return }
        let (names, bars, wallpaper, fullScreens) = Self.systemWindows()
        if bars != self.bars {
            self.bars = bars
            onBar()
        }
        let shield = names.contains("ExposeShieldWindow"), spaces = names.contains("Spaces Bar"), desktop = names.contains("ShowDesktopOverlay")
        // La barre des bureaux arrive la première, et part la dernière, quand les menus sont déjà revenus.
        if shield { sawShield = true } else if spaces == false { sawShield = false }
        // Bureau affiché : la barre reste sombre, mais fixe. « Event Shield Window » n'est là que pendant l'animation.
        let moves = names.contains("Event Shield Window")
        let over = shield || (spaces && sawShield == false), now = over || (desktop && moves)
        // Mission Control ouvert, cette fenêtre s'en va ; elle revient quand il se ferme, juste avant les icônes.
        isOpen = over && (isOpen || moves == false)
        let fades = over && (isOpen && moves) == false
        if now != isActive || fades != fadesBar || (now && fullScreens != self.fullScreens) {
            (isActive, fadesBar, self.fullScreens) = (now, fades, fullScreens)
            onChange()
        }
        guard shield || spaces || desktop else {
            if wallpaper != self.wallpaper {
                self.wallpaper = wallpaper
                onWallpaper()
            }
            return
        }
        let delay = Date().timeIntervalSince(announcedAt) < 1 ? 0.02 : 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.look(mine) }
    }

    /// Vrai si la barre de l'écran dont le haut est à cette hauteur est cachée. En plein écran, `MenuBarAgent` pose là une fenêtre, à la couche des
    /// icônes, tant qu'elle l'est ; un jeu, lui, peut la faire enlever tout à fait : nil.
    func hidesBar(at top: CGFloat) -> Bool? { bars[top] }
    var knowsBars: Bool { bars.isEmpty == false }
    /// Les écrans ont changé, et leurs barres avec eux : regarder de nouveau, et le dire (`onBar`).
    func forgetBars() {
        bars = [:]
        announced()
    }
    /// Vrai si Mission Control s'ouvre ou se ferme sur un plein écran, sur cet écran.
    func showsFullScreen(on screen: CGDirectDisplayID?) -> Bool {
        isActive && screen.map(fullScreens.contains) == true
    }

    /// Pareil que `hidesBar`, regardé à l'instant. Faux si rien ne dit qu'elle est cachée.
    static func barIsHidden(at top: CGFloat) -> Bool { systemWindows().bars[top] == true }

    /// Fenêtres du système à l'écran : le nom de celles de WindowManager, qui dessine les effets (macOS ne le donne qu'avec
    /// l'Enregistrement de l'écran), les barres des menus, le numéro de celles du fond d'écran, sous les icônes du bureau, et les écrans où l'une
    /// d'elles annonce un plein écran, même tout petit, dans Mission Control.
    private static func systemWindows() -> (names: Set<String>, bars: [CGFloat: Bool], wallpaper: Set<Int>, fullScreens: Set<CGDirectDisplayID>) {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        func frame(_ window: [String: Any]) -> CGRect? { window[kCGWindowBounds as String].flatMap { CGRect(dictionaryRepresentation: $0 as! CFDictionary) } }
        var names = Set<String>(), bars: [CGFloat: Bool] = [:], wallpaper = Set<Int>(), fullScreens = Set<CGDirectDisplayID>()
        for window in list {
            let owner = window[kCGWindowOwnerName as String] as? String, layer = window[kCGWindowLayer as String] as? Int ?? 0
            if owner == "WindowManager", let name = window[kCGWindowName as String] as? String {
                names.insert(name)
                if name == "Fullscreen Backdrop", let frame = frame(window) {
                    var screen = CGDirectDisplayID(), count: UInt32 = 0
                    if CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &screen, &count) == .success, count > 0 { fullScreens.insert(screen) }
                }
            }
            if layer < Int(CGWindowLevelForKey(.desktopWindow)), let number = window[kCGWindowNumber as String] as? Int { wallpaper.insert(number) }
            let isBar = layer == Int(CGWindowLevelForKey(.mainMenuWindow)), isCover = layer == Int(CGWindowLevelForKey(.statusWindow)) && owner == "MenuBarAgent"
            if isBar || isCover, let frame = frame(window), frame.width > 500, frame.height < 60 { bars[frame.minY] = isCover || bars[frame.minY] == true }
        }
        return (names, bars, wallpaper, fullScreens)
    }
}
#endif
