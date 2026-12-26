// Dessine l'icône de Tidybar et crée Ressources/Tidybar.icns, que build.sh copie dans l'app.
//   swift tools/icone.swift
import AppKit

/// Une barre des menus, ses « … », et la liste qui s'ouvre dessous. Dessin sur une grille de 1024 points.
func draw(_ side: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    func shadow(_ alpha: CGFloat, _ blur: CGFloat, _ drop: CGFloat) {
        c.setShadow(offset: CGSize(width: 0, height: -drop * CGFloat(side) / 1024), blur: blur * CGFloat(side) / 1024, color: color(0, alpha).cgColor)
    }

    // Fond, au format des icônes de macOS : 824 points dans 1024.
    let tile = shape(100, 100, 824, 824, 186)
    c.saveGState(); shadow(0.3, 24, 10); color(0x5B3FD9).setFill(); tile.fill(); c.restoreGState()
    c.saveGState()
    tile.addClip()
    NSGradient(colors: [color(0x5B45E0), color(0xB04FC4), color(0xEE5F86)])!.draw(in: tile.bounds, angle: -60)

    // La barre des menus et ses « … ».
    color(0xFFFFFF, 0.24).setFill()
    NSRect(x: 100, y: 716, width: 824, height: 208).fill()
    color(0xFFFFFF).setFill()
    for x in [436, 590, 744] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: x - 47, y: 773, width: 94, height: 94)).fill() }

    // La liste : trois apps.
    c.saveGState(); shadow(0.28, 40, 14); color(0xFFFFFF).setFill()
    let list = shape(286, 196, 552, 470, 62)
    list.fill(); c.restoreGState()
    for (i, tint) in [0x5B45E0, 0xEE5F86, 0xF7A23B].enumerated() {
        let y = 540 - CGFloat(i) * 142
        color(tint).setFill(); shape(336, y, 84, 84, 24).fill()
        color(0x3A3357, 0.26).setFill(); shape(456, y + 24, [300, 230, 268][i], 36, 18).fill()
    }
    c.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = here.appendingPathComponent(".build/Tidybar.iconset"), out = here.appendingPathComponent("Ressources")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try! draw(size * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", out.appendingPathComponent("Tidybar.icns").path]
try! tool.run()
tool.waitUntilExit()
print(tool.terminationStatus == 0 ? "Icône créée : Ressources/Tidybar.icns" : "iconutil a échoué")
