import ReliefCore
import SwiftUI

private struct TreemapCell: Identifiable {
    var entry: FileEntry
    var rect: CGRect
    var id: UUID { entry.id }
}

struct TreemapView: View {
    var entries: [FileEntry]
    var selectedID: UUID?
    var onSelect: (FileEntry) -> Void
    var onOpen: (FileEntry) -> Void

    var body: some View {
        GeometryReader { proxy in
            let cells = TreemapLayout.cells(
                for: Array(entries.filter { $0.effectiveSize > 0 }.prefix(600)),
                in: CGRect(origin: .zero, size: proxy.size)
            )
            ZStack(alignment: .topLeading) {
                ForEach(cells) { cell in
                    let color = ReliefTheme.color(for: cell.entry.category)
                    Button {
                        if cell.entry.isDirectory {
                            onOpen(cell.entry)
                        } else {
                            onSelect(cell.entry)
                        }
                    } label: {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(color.gradient)
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(
                                    selectedID == cell.entry.id ? Color.white : Color.black.opacity(0.18),
                                    lineWidth: selectedID == cell.entry.id ? 3 : 1
                                )
                            if cell.rect.width > 72, cell.rect.height > 44 {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cell.entry.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(cell.rect.height > 68 ? 2 : 1)
                                    Text(ByteCountFormatter.relief.string(fromByteCount: cell.entry.effectiveSize))
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .opacity(0.82)
                                }
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                                .padding(7)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .frame(width: max(cell.rect.width - 2, 0), height: max(cell.rect.height - 2, 0))
                    .offset(x: cell.rect.minX + 1, y: cell.rect.minY + 1)
                    .help("\(cell.entry.path)\n\(ByteCountFormatter.relief.string(fromByteCount: cell.entry.effectiveSize))")
                    .accessibilityLabel("\(cell.entry.name), \(ByteCountFormatter.relief.string(fromByteCount: cell.entry.effectiveSize))")
                    .accessibilityHint(cell.entry.isDirectory ? "Opens this folder in the treemap" : "Selects this file")
                }
            }
        }
        .background(Color.black.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(ReliefTheme.border))
    }
}

private enum TreemapLayout {
    static func cells(for entries: [FileEntry], in rect: CGRect) -> [TreemapCell] {
        let sorted = entries.sorted { $0.effectiveSize > $1.effectiveSize }
        return split(sorted, in: rect)
    }

    private static func split(_ entries: [FileEntry], in rect: CGRect) -> [TreemapCell] {
        guard !entries.isEmpty, rect.width > 1, rect.height > 1 else { return [] }
        if entries.count == 1 {
            return [TreemapCell(entry: entries[0], rect: rect)]
        }
        let total = entries.reduce(Int64(0)) { $0 + max($1.effectiveSize, 1) }
        let half = Double(total) / 2
        var running = 0.0
        var splitIndex = 1
        for index in 0..<(entries.count - 1) {
            running += Double(max(entries[index].effectiveSize, 1))
            splitIndex = index + 1
            if running >= half { break }
        }
        let leading = Array(entries[..<splitIndex])
        let trailing = Array(entries[splitIndex...])
        let fraction = min(max(running / Double(max(total, 1)), 0.08), 0.92)
        if rect.width >= rect.height {
            let leadingWidth = rect.width * fraction
            let first = CGRect(x: rect.minX, y: rect.minY, width: leadingWidth, height: rect.height)
            let second = CGRect(x: rect.minX + leadingWidth, y: rect.minY, width: rect.width - leadingWidth, height: rect.height)
            return split(leading, in: first) + split(trailing, in: second)
        } else {
            let leadingHeight = rect.height * fraction
            let first = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: leadingHeight)
            let second = CGRect(x: rect.minX, y: rect.minY + leadingHeight, width: rect.width, height: rect.height - leadingHeight)
            return split(leading, in: first) + split(trailing, in: second)
        }
    }
}

