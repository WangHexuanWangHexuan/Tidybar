import Foundation

/// À quel bureau est chaque copie de la barre. macOS ne le dit pas, et leur ordre ne veut rien dire (mesuré avec trois bureaux). On l'apprend à mesure
/// que l'utilisateur les visite : notre icône n'est à sa vraie place que dans la copie du bureau à l'écran.
public struct BarCopies: Equatable, Sendable {
    private var copyOf: [UInt64: String] = [:]   // bureau : sa copie, d'après `AXNode.identifier`
    public init() {}

    /// Retient la copie de ce bureau, qui est à l'écran. `x` : milieu de notre icône. Si plusieurs conviennent, elles se ressemblent, et rien ne presse.
    public mutating func learn(_ desktop: UInt64, in bar: AXNode, ownAt x: CGFloat, ownPID: Int32, ownName: String) {
        let fitting = OverflowModel.copies(of: bar).filter {
            OverflowModel.ownGroupFrame(in: $0, ownPID: ownPID, ownName: ownName).map { abs($0.midX - x) <= 3 } == true
        }
        guard fitting.count == 1, let id = Self.id(of: fitting[0]) else { return }
        copyOf = copyOf.filter { $0.value != id }
        copyOf[desktop] = id
    }

    /// La copie de ce bureau. Nil si on ne sait pas la distinguer d'autres, où les icônes sont ailleurs.
    public func copy(of desktop: UInt64, in bar: AXNode, ownPID: Int32, ownName: String) -> AXNode? {
        let copies = OverflowModel.copies(of: bar)
        if let id = copyOf[desktop], let mine = copies.first(where: { Self.id(of: $0) == id }) { return mine }
        let taken = Set(copyOf.values), left = copies.filter { Self.id(of: $0).map(taken.contains) != true }
        func places(_ copy: AXNode) -> [CGRect?] {
            [OverflowModel.ownGroupFrame(in: copy, ownPID: ownPID, ownName: ownName), OverflowModel.arrowFrame(in: copy)]
        }
        guard let first = left.first, left.allSatisfy({ places($0) == places(first) }) else { return nil }
        return first
    }

    private static func id(of copy: AXNode) -> String? { copy.children.first.map(\.identifier).flatMap { $0.isEmpty ? nil : $0 } }
}
