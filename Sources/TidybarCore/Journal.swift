import Foundation

/// Petit journal local des dernières ouvertures, pour comprendre un échec.
/// Ne contient que des noms d'apps et des positions.
public struct Journal {
    public let url: URL
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    public init(url: URL) { self.url = url }

    /// À chaque lancement : ne garder que la fin, pour que le journal ne grossisse pas sans limite. Les essais
    /// d'avant une réinstallation restent lisibles.
    public func trim(keeping count: Int = 400) {
        let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").suffix(count)
        try? Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
    }

    public func note(_ text: String) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(Self.clock.string(from: Date())) \(text)\n".utf8))
    }
}
