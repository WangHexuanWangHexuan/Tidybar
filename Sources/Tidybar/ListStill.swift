#if os(macOS)
import AppKit
import TidybarCore

/// Image figée de la liste, posée dessus le temps de basculer une app comme Caffeine. Il lui faut un vrai clic dans la barre,
/// qui ferme la liste : Tidybar la rouvre juste après. On ne la voit ni partir ni revenir, seulement la tasse changer.
final class ListStill {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let view = NSImageView()
    private var turn = 0
    private var shot: Task<(image: CGImage, frame: CGRect)?, Never>?

    init() {
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = false   // un second clic trop rapide ne doit pas toucher la fenêtre qui est derrière
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        view.imageScaling = .scaleAxesIndependently
        panel.contentView = view
    }

    /// À appeler dès que le bouton est enfoncé : la photo sera prête quand il sera relâché.
    func prepare() {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), let frame = Self.listFrame() else { shot = nil; return }
        shot = Task.detached(priority: .userInitiated) { await BarCamera.capture(frame, .screen).map { ($0, frame) } }
    }

    /// Pose l'image sur la liste. Faux si la photo manque, ou arrive quand la liste est déjà revenue.
    @MainActor
    func show() async -> Bool {
        let asked = turn
        guard let taken = await shot?.value, asked == turn, let height = NSScreen.screens.first?.frame.height else { return false }
        shot = nil
        turn += 1
        let mine = turn
        view.image = NSImage(cgImage: taken.image, size: taken.frame.size)
        panel.ignoresMouseEvents = false
        panel.setFrame(ArrowCoverGeometry.cocoaFrame(fromCG: taken.frame, primaryHeight: height), display: true)
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in   // quoi qu'il arrive, elle ne reste pas
            if self?.turn == mine { self?.hide() }
        }
        return true
    }

    /// La vraie liste est revenue dessous : c'est à elle de recevoir la souris. L'image s'en va quand elle est dessinée.
    func handOver() {
        guard panel.isVisible else { turn += 1; return }   // une photo encore en route ne servira plus
        panel.ignoresMouseEvents = true
        let mine = turn
        func after(_ delay: Double, _ work: @escaping () -> Void) {   // marche aussi pendant qu'une liste est ouverte
            RunLoop.main.add(Timer(timeInterval: delay, repeats: false) { _ in work() }, forMode: .common)
        }
        after(0.05) { MenuBarMover.announcePointer() }   // la ligne sous le curseur se surligne sans attendre qu'il bouge
        after(0.12) { [weak self] in if self?.turn == mine { self?.hide() } }
    }

    func hide() {
        turn += 1
        shot = nil
        panel.orderOut(nil)
        view.image = nil
    }

    /// Place de notre liste à l'écran, ombre comprise : la plus grande de nos fenêtres au niveau des menus. Sans la barre, où
    /// se trouve l'icône à cliquer.
    private static func listFrame() -> CGRect? {
        let own = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let frames = list.compactMap { w -> CGRect? in
            guard w[kCGWindowOwnerPID as String] as? Int32 == own, w[kCGWindowLayer as String] as? Int == NSWindow.Level.popUpMenu.rawValue,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: dict as CFDictionary)
        }
        guard let frame = frames.max(by: { $0.width * $0.height < $1.width * $1.height }),
              let screen = NSScreen.screens.first(where: { CGDisplayBounds($0.tidyDisplayID ?? CGMainDisplayID()).intersects(frame) }) else { return nil }
        var room = CGDisplayBounds(screen.tidyDisplayID ?? CGMainDisplayID())
        let bar = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        room.origin.y += bar
        room.size.height -= bar
        let shown = frame.intersection(room).integral
        return shown.isEmpty ? nil : shown
    }
}
#endif
