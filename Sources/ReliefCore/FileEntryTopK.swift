import Foundation

struct FileEntryTopK {
    private let limit: Int
    private var heap: [FileEntry] = []

    init(limit: Int) {
        self.limit = max(limit, 0)
        heap.reserveCapacity(max(limit, 0))
    }

    mutating func insert(_ entry: FileEntry) {
        guard limit > 0 else { return }
        if heap.count < limit {
            heap.append(entry)
            siftUp(from: heap.count - 1)
        } else if Self.isPreferred(entry, heap[0]) {
            heap[0] = entry
            siftDown(from: 0)
        }
    }

    func sortedEntries() -> [FileEntry] {
        heap.sorted(by: Self.isPreferred)
    }

    static func isPreferred(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
        if lhs.effectiveSize != rhs.effectiveSize {
            return lhs.effectiveSize > rhs.effectiveSize
        }
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.path < rhs.path
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard Self.isPreferred(heap[parent], heap[child]) else { break }
            heap.swapAt(parent, child)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            guard left < heap.count else { return }
            let right = left + 1
            var worseChild = left
            if right < heap.count, Self.isPreferred(heap[left], heap[right]) {
                worseChild = right
            }
            guard Self.isPreferred(heap[parent], heap[worseChild]) else { return }
            heap.swapAt(parent, worseChild)
            parent = worseChild
        }
    }
}
