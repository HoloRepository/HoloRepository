import Foundation

extension Array where Element: Identifiable {
    /// The list with some of its items dragged to another place, as the sidebar's `onMove` gives it: `offsets`
    /// and `destination` count only the items `shown` lists (in the list's order). Items not shown keep their
    /// places, and the shown ones fill the places shown ones had, in their new order. Nil when nothing moves.
    func moving(_ shown: [Element.ID], fromOffsets offsets: IndexSet, toOffset destination: Int) -> [Element]? {
        let valid = offsets.filteredIndexSet { $0 < shown.count }
        guard !valid.isEmpty else { return nil }
        let moved = valid.map { shown[$0] }
        var order = shown.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let at = Swift.min(destination, shown.count) - valid.count(in: 0..<Swift.min(destination, shown.count))
        order.insert(contentsOf: moved, at: Swift.max(0, Swift.min(at, order.count)))
        guard order != shown else { return nil }

        let byID = Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let isShown = Set(shown)
        var next = order.makeIterator()
        return map { item in
            guard isShown.contains(item.id), let id = next.next(), let replacement = byID[id] else { return item }
            return replacement
        }
    }
}
