#if os(macOS)
import AppKit
import ColorSync
import TidybarCore

/// Les bureaux de Mission Control. Ces fonctions de macOS ne sont pas documentées : si l'une manque, `on` rend nil, et Tidybar fait comme
/// s'il n'y avait qu'un bureau.
enum Desktops {
    private typealias Connection = @convention(c) () -> Int32
    private typealias List = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Change = @convention(c) (Int32, CFArray, CFArray) -> Void
    private typealias Places = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static func function<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }   // toutes les bibliothèques déjà chargées
    }
    private static let connection = function("CGSMainConnectionID", Connection.self).map { $0() }
    private static let list = function("CGSCopyManagedDisplaySpaces", List.self)
    private static let add = function("CGSAddWindowsToSpaces", Change.self)
    private static let remove = function("CGSRemoveWindowsFromSpaces", Change.self)
    private static let places = function("CGSCopySpacesForWindows", Places.self)

    /// Pour chaque écran, celui qu'on y voit, et tous, de gauche à droite, dont ceux qui sont une app en plein écran. Il n'y a qu'un groupe si les
    /// écrans changent de bureau ensemble.
    private static var groups: [(screen: String, current: UInt64, all: [UInt64], full: Set<UInt64>)] {
        guard let connection, add != nil, remove != nil, let list = list?(connection)?.takeRetainedValue() as? [[String: Any]] else { return [] }
        func id(_ space: Any?) -> UInt64? { ((space as? [String: Any])?["id64"] as? NSNumber)?.uint64Value }
        return list.compactMap { group in
            let spaces = group["Spaces"] as? [Any] ?? [], full = spaces.filter { (($0 as? [String: Any])?["type"] as? NSNumber)?.intValue == 4 }
            return id(group["Current Space"]).map { ("\(group["Display Identifier"] ?? "")", $0, spaces.compactMap(id), Set(full.compactMap(id))) }
        }
    }

    /// La copie de la barre qui est dans chacun.
    static var bars = BarCopies()

    /// Ceux de cet écran. L'écran principal s'il n'est pas précisé.
    static func on(_ screen: CGDirectDisplayID?) -> (current: UInt64, all: [UInt64], full: Set<UInt64>)? {
        let groups = groups
        guard groups.count > 1 else { return groups.first.map { ($0.current, $0.all, $0.full) } }
        let name = CGDisplayCreateUUIDFromDisplayID(screen ?? CGMainDisplayID()).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        return groups.first { $0.screen == name }.map { ($0.current, $0.all, $0.full) }
    }

    /// Vrai si cette fenêtre est ouverte sur un bureau, même s'il n'est pas à l'écran. Une app garde souvent, sans bureau, un panneau fermé.
    static func contain(_ window: Int) -> Bool {
        guard let connection, let found = places?(connection, 7, [window] as CFArray)?.takeRetainedValue() as? [Any] else { return false }
        return found.isEmpty == false
    }

    /// Met une fenêtre dans ce bureau, et seulement là, même s'il n'est pas à l'écran.
    static func put(_ window: NSWindow, in desktop: UInt64) {
        guard let connection, window.windowNumber > 0 else { return }
        let number = [window.windowNumber] as CFArray, others = groups.flatMap(\.all).filter { $0 != desktop }
        add?(connection, number, [desktop] as CFArray)
        if others.isEmpty == false { remove?(connection, number, others as CFArray) }
    }
}
#endif
