#if os(macOS)
import AppKit

/// Cache et remontre le curseur. macOS ignore cette demande d'une app en arrière-plan, sauf avec un réglage de
/// connexion qu'Apple ne documente pas. S'il disparaît un jour, les clics marcheront encore, mais le curseur sautera.
private enum Pointer {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let allowed: Bool = {
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)   // toutes les bibliothèques déjà chargées
        guard let connection = dlsym(anywhere, "CGSMainConnectionID"),
              let set = dlsym(anywhere, "CGSSetConnectionProperty") else { return false }
        let mine = unsafeBitCast(connection, to: Connection.self)()
        return unsafeBitCast(set, to: SetProperty.self)(mine, mine, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    /// Faux si macOS refuse. À chaque `hide` réussi doit répondre un `show`.
    static func hide() -> Bool { allowed && CGDisplayHideCursor(CGMainDisplayID()) == .success }
    static func show() { CGDisplayShowCursor(CGMainDisplayID()) }
}

/// Simule un ⌘-glisser d'icône de la barre des menus, comme le ferait l'utilisateur.
/// Nécessite l'autorisation Accessibilité. Le curseur est remis en place à la fin.
enum MenuBarMover {
    /// Vrai clic gauche, sans que le curseur bouge à l'écran : il est caché, part et revient en 1 à 3 ms, puis
    /// réapparaît là où il était. PasteNow ne réagit à rien d'autre qu'un vrai clic.
    @MainActor
    static func click(at p: CGPoint) async {
        let hidden = Pointer.hide()
        // L'écran le plus lent doit s'être redessiné sans le curseur avant qu'il parte, puis après son retour.
        let slowest = NSScreen.screens.map { $0.maximumFramesPerSecond }.min() ?? 60
        let redraw = UInt64(1_000_000_000 / max(slowest, 30) + 4_000_000)
        if hidden { try? await Task.sleep(nanoseconds: redraw) }
        await Task.detached(priority: .high) { send(clickAt: p) }.value
        guard hidden else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: redraw)
            Pointer.show()
        }
    }

    /// Les événements simulés emmènent aussi la vraie souris : sans la remettre à sa place, le curseur sauterait sur
    /// l'icône au prochain geste de l'utilisateur. Trop tôt, ça ne sert à rien : macOS n'a pas fini de traiter le clic.
    private static func send(clickAt p: CGPoint) {
        guard let home = CGEvent(source: nil)?.location else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        func post(_ type: CGEventType, at place: CGPoint) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: .left)
            event?.flags = []
            if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
            event?.post(tap: .cgSessionEventTap)
        }
        post(.mouseMoved, at: p)
        post(.leftMouseDown, at: p)
        post(.leftMouseUp, at: p)
        usleep(18_000)
        keepMouseAlive?(0)
        CGWarpMouseCursorPosition(home)
        post(.mouseMoved, at: home)   // sans lui, l'app survolée garde son info-bulle affichée
    }

    /// Signale que le curseur est là où il est, sans le bouger : une liste tout juste ouverte dessous ne le sait pas encore.
    static func announcePointer() {
        guard let home = CGEvent(source: nil)?.location else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: home, mouseButton: .left)?.post(tap: .cgSessionEventTap)
    }

    /// Durée pendant laquelle macOS ignore la vraie souris après un `CGWarpMouseCursorPosition` : un quart de seconde si
    /// on ne la change pas. La fonction est retirée de Swift, mais c'est la seule qui marche.
    private static let keepMouseAlive: ((Double) -> Void)? = {
        typealias SetInterval = @convention(c) (Double) -> Int32
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSetLocalEventsSuppressionInterval") else { return nil }
        return { _ = unsafeBitCast(f, to: SetInterval.self)($0) }
    }()

    /// Remet le curseur en place ET le signale : sans cet événement, l'app survolée croit que
    /// la souris est toujours sur son icône, et son info-bulle reste affichée.
    @MainActor
    private static func returnPointer(to p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cgSessionEventTap)
        _ = CGWarpMouseCursorPosition(p)
    }

    @MainActor
    static func commandDrag(from: CGPoint, to: CGPoint) async {
        let saved = CGEvent(source: nil)?.location
        let src = CGEventSource(stateID: .hidSystemState)
        func mouse(_ type: CGEventType, _ p: CGPoint) {
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        func command(_ down: Bool) {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(0x37), keyDown: down) // touche ⌘
            e?.flags = down ? .maskCommand : []
            e?.post(tap: .cghidEventTap)
        }
        command(true)
        mouse(.mouseMoved, from)
        try? await Task.sleep(nanoseconds: 80_000_000)
        mouse(.leftMouseDown, from)
        try? await Task.sleep(nanoseconds: 150_000_000)
        let steps = 20
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        try? await Task.sleep(nanoseconds: 120_000_000)
        mouse(.leftMouseUp, to)
        command(false)
        if let saved { returnPointer(to: saved) }
    }
}
#endif
