// App témoin : une icône de barre fabriquée d'une certaine façon (clé TemoinType). Elle note ce qui lui arrive, et se referme seule.
import AppKit
let type = Bundle.main.object(forInfoDictionaryKey: "TemoinType") as? String ?? "menu"
let file = Bundle.main.object(forInfoDictionaryKey: "TemoinLog") as? String ?? "/dev/null"
let clock = DateFormatter(); clock.dateFormat = "HH:mm:ss.SSS"
func note(_ s: String) {
    let line = "\(clock.string(from: Date())) [\(type)] \(s)\n"
    if let h = FileHandle(forWritingAtPath: file) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
}
func event() -> String { NSApp.currentEvent.map { e in ["1": "enfoncé", "2": "relâché"]["\(e.type.rawValue)"] ?? "type \(e.type.rawValue)" } ?? "aucun" }
final class Clickable: NSView {   // comme les icônes d'Electron : une vue posée sur le bouton, qui traite la souris elle-même
    var down: () -> Void = {}
    override func mouseDown(with event: NSEvent) { down() }
}
final class Delegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    var on = false
    var items: [NSStatusItem] = [], popover: NSPopover?, panel: NSPanel?, window: NSWindow?, frame = NSRect.zero
    func menu(_ title: String) -> NSMenu { let m = NSMenu(title: title); m.delegate = self; for i in 1...4 { m.addItem(withTitle: "\(title) \(i)", action: nil, keyEquivalent: "") }; return m }
    func applicationDidFinishLaunching(_ n: Notification) {
        for i in 0..<(type == "deux" ? 2 : 1) {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); items.append(item)
            let b = item.button!
            b.image = NSImage(systemSymbolName: type == "deux" ? "\(i + 1).circle" : "\(type.prefix(1)).circle", accessibilityDescription: type)
            b.target = self; b.action = #selector(act(_:))
            switch type {
            case "menu": item.menu = menu("Menu")
            case "deux": item.menu = menu("Icône \(i + 1)"); b.toolTip = "Icône \(i + 1)"
            case "enfonce": b.sendAction(on: [.leftMouseDown])
            case "evenement", "bouge", "bascule-clic": b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            case "vue":
                b.action = nil
                let v = Clickable(frame: b.bounds); v.autoresizingMask = [.width, .height]; b.addSubview(v)
                v.down = { [weak self] in note("vue touchée"); let m = self!.menu("Vue"); m.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: b) }
            default: break
            }
        }
        note("prête")
    }
    @objc func act(_ sender: NSStatusBarButton) {
        note("action, événement \(event())")
        switch type {
        case "bascule", "bascule-clic":
            if type == "bascule-clic", NSApp.currentEvent?.type != .leftMouseUp { return }
            on.toggle(); sender.image = NSImage(systemSymbolName: on ? "sun.max.fill" : "moon", accessibilityDescription: type); note(on ? "ALLUMÉE" : "ÉTEINTE"); return
        case "evenement", "bouge": guard NSApp.currentEvent?.type == .leftMouseUp else { return }
        case "enfonce": guard NSApp.currentEvent?.type == .leftMouseDown else { return }
        case "lente": usleep(600_000)
        default: break
        }
        switch type {
        case "fenetre":
            if window == nil { window = NSWindow(contentRect: NSRect(x: 500, y: 400, width: 260, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false); window!.title = "Témoin"; window!.isReleasedWhenClosed = false }
            NSApp.activate(ignoringOtherApps: true); window!.makeKeyAndOrderFront(nil); note("fenêtre ouverte")
            later { self.window!.orderOut(nil); NSApp.hide(nil); note("se referme seule") }
        case "panneau", "enfonce", "bouge":
            if let panel, panel.isVisible { panel.orderOut(nil); note("PANNEAU REFERMÉ PAR UN 2e APPUI"); return }
            let f = sender.window!.frame
            if panel == nil { panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false); panel!.level = .popUpMenu; panel!.titlebarAppearsTransparent = true }
            panel!.setFrame(NSRect(x: f.minX, y: f.minY - 160, width: 220, height: 156), display: true); panel!.orderFrontRegardless(); frame = f
            note("panneau ouvert en x \(Int(f.minX))")
            if type == "bouge" { watch(sender) }
            later { if self.panel!.isVisible { self.panel!.orderOut(nil); note("se referme seule") } }
        default:
            if let popover, popover.isShown { popover.performClose(nil); note("BULLE REFERMÉE PAR UN 2e APPUI"); return }
            let p = NSPopover(); p.behavior = .transient; p.delegate = self; p.contentSize = NSSize(width: 200, height: 120)
            p.contentViewController = NSViewController(); p.contentViewController!.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
            p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY); popover = p
            note("bulle ouverte en x \(Int(p.contentViewController!.view.window?.frame.minX ?? -1))")
            trace(p)
            later { if p.isShown { p.performClose(nil); note("se referme seule") } }
        }
    }
    /// Comme Météo : le panneau se ferme si l'icône bouge.
    func watch(_ b: NSStatusBarButton) {
        Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { t in
            guard let p = self.panel, p.isVisible else { t.invalidate(); return }
            if abs((b.window?.frame.minX ?? 0) - self.frame.minX) > 3 { p.orderOut(nil); note("PANNEAU FERMÉ : l'icône a bougé de \(Int(self.frame.minX)) à \(Int(b.window?.frame.minX ?? 0))"); t.invalidate() }
        }
    }
    func trace(_ p: NSPopover) {
        var last = Int(p.contentViewController?.view.window?.frame.minX ?? -1)
        Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { t in
            guard p.isShown, let w = p.contentViewController?.view.window else { t.invalidate(); return }
            if abs(Int(w.frame.minX) - last) > 3 { note("LA BULLE BOUGE : de x \(last) à \(Int(w.frame.minX))"); last = Int(w.frame.minX) }
        }
    }
    func later(_ f: @escaping () -> Void) { RunLoop.main.add(Timer(timeInterval: 1.15, repeats: false) { _ in f() }, forMode: .common) }
    func popoverDidClose(_ n: Notification) { note("bulle fermée") }
    func menuWillOpen(_ m: NSMenu) { note("menu « \(m.title) » ouvert, événement \(event())"); later { m.cancelTracking() } }
    func menuDidClose(_ m: NSMenu) { note("menu fermé") }
}
let d = Delegate(); NSApplication.shared.delegate = d; NSApp.setActivationPolicy(.accessory); NSApp.run()
