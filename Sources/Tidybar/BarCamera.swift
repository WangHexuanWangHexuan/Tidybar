#if os(macOS)
import AppKit
import ScreenCaptureKit
import TidybarCore

/// Photographie un morceau de la barre des menus. Rien n'est enregistré, sauf `save` en cas d'échec d'ouverture.
enum BarCamera {
    enum Subject {
        case wallpaper   // le fond d'écran seul
        case bar         // ce que l'utilisateur voit, sans les fenêtres de Tidybar
        case screen      // exactement ce que l'utilisateur voit
    }

    @available(macOS 14.0, *)
    static func capture(_ rect: CGRect, _ subject: Subject) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { CGDisplayBounds($0.displayID).intersects(rect) }) else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let without = content.windows.filter { w in
            switch subject {
            case .wallpaper: return w.windowLayer >= 0   // barre, icônes, fenêtres, Dock
            case .bar: return w.owningApplication?.processID == own
            case .screen: return false
            }
        }
        let filter = SCContentFilter(display: display, excludingWindows: without)
        if #available(macOS 14.2, *), subject != .wallpaper { filter.includeMenuBar = true }
        let config = SCStreamConfiguration()
        config.sourceRect = ArrowCoverGeometry.displayLocal(rect, displayOrigin: CGDisplayBounds(display.displayID).origin)
        let scale = NSScreen.screens.first(where: { $0.tidyDisplayID == display.displayID })?.backingScaleFactor ?? 2
        config.width = max(1, Int(rect.width * scale))
        config.height = max(1, Int(rect.height * scale))
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func pixels(of image: CGImage, in space: CGColorSpace) -> PixelGrid? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? PixelGrid(width: w, height: h, bytes: bytes) : nil
    }

    /// Vrai si rien n'a bougé d'une photo à l'autre, dans cette bande (en points, depuis leur bord gauche). `width` : leur largeur en points.
    static func areAlike(_ a: CGImage, _ b: CGImage, in zone: ClosedRange<CGFloat>, width: CGFloat) -> Bool {
        let space = CGColorSpaceCreateDeviceRGB(), scale = CGFloat(a.width) / width
        let part = CGRect(x: zone.lowerBound * scale, y: 0, width: (zone.upperBound - zone.lowerBound) * scale, height: CGFloat(a.height)).integral
        guard let a = a.cropping(to: part).flatMap({ pixels(of: $0, in: space) }), let b = b.cropping(to: part).flatMap({ pixels(of: $0, in: space) }),
              a.bytes.count == b.bytes.count else { return false }
        return zip(a.bytes, b.bytes).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 12 ? 1 : 0) } < 10
    }

    static func image(from grid: PixelGrid, in space: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(grid.bytes) as CFData) else { return nil }
        return CGImage(width: grid.width, height: grid.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: grid.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Garde une image de la barre à côté du journal, pour comprendre un échec. Reste sur le Mac.
    static func save(_ image: CGImage, to url: URL) {
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}

extension NSScreen {
    /// Celui du Mac, s'il a une encoche et qu'il est allumé.
    static var withNotch: NSScreen? { screens.first { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil } }
    var tidyDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
#endif
