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
    @State private var hoveredID: UUID?

    var body: some View {
        let positiveEntries = entries.filter { $0.effectiveSize > 0 }
        if positiveEntries.isEmpty {
            ContentUnavailableView(
                "Nothing to Map",
                systemImage: "square.grid.3x3",
                description: Text("This folder has no items with allocated size.")
            )
        } else {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let cells = TreemapLayout.cells(
                        for: Array(positiveEntries.prefix(600)),
                        in: CGRect(origin: .zero, size: proxy.size)
                    )
                    ZStack(alignment: .topLeading) {
                        ForEach(cells) { cell in
                            let color = ReliefTheme.color(for: cell.entry.category)
                            Button {
                                onSelect(cell.entry)
                            } label: {
                                ZStack(alignment: .topLeading) {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(color.gradient)
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(
                                            borderColor(for: cell.entry),
                                            lineWidth: borderWidth(for: cell.entry)
                                        )
                                    if cell.rect.width > 72, cell.rect.height > 44 {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(cell.entry.name)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(cell.rect.height > 68 ? 2 : 1)
                                            Text(ByteCountFormatter.relief.string(
                                                fromByteCount: cell.entry.effectiveSize
                                            ))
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
                            .frame(
                                width: max(cell.rect.width - 2, 0),
                                height: max(cell.rect.height - 2, 0)
                            )
                            .offset(x: cell.rect.minX + 1, y: cell.rect.minY + 1)
                            .onHover { isHovering in
                                if isHovering {
                                    hoveredID = cell.entry.id
                                } else if hoveredID == cell.entry.id {
                                    hoveredID = nil
                                }
                            }
                            .onTapGesture(count: 2) {
                                if cell.entry.isDirectory {
                                    onOpen(cell.entry)
                                }
                            }
                            .reliefTooltip(
                                tooltip(for: cell.entry),
                                isEnabled: hoveredID == cell.entry.id
                            )
                            .accessibilityLabel(
                                "\(cell.entry.name), \(ByteCountFormatter.relief.string(fromByteCount: cell.entry.effectiveSize))"
                            )
                            .accessibilityHint(
                                cell.entry.isDirectory
                                    ? "Selects this folder. Double-click to open it in Relief."
                                    : "Selects this file and shows its details."
                            )
                        }
                    }
                }
                .background(Color.black.opacity(0.08))

                Divider()
                detailBar(positiveEntries: positiveEntries)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ReliefTheme.border))
        }
    }

    private var scopeTotal: Int64 {
        entries.reduce(0) { $0 + max($1.effectiveSize, 0) }
    }

    private var detailEntry: FileEntry? {
        let id = hoveredID ?? selectedID
        return entries.first { $0.id == id }
    }

    private func borderColor(for entry: FileEntry) -> Color {
        if selectedID == entry.id {
            return .white
        }
        if hoveredID == entry.id {
            return .white.opacity(0.75)
        }
        return .black.opacity(0.18)
    }

    private func borderWidth(for entry: FileEntry) -> CGFloat {
        selectedID == entry.id ? 3 : (hoveredID == entry.id ? 2 : 1)
    }

    @ViewBuilder
    private func detailBar(positiveEntries: [FileEntry]) -> some View {
        HStack(spacing: 9) {
            if let entry = detailEntry {
                EntryIcon(entry: entry)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(entry.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Text(entry.category.displayName)
                    .foregroundStyle(.secondary)
                Text(ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize))
                    .monospacedDigit()
                Text(percentage(for: entry))
                    .foregroundStyle(.secondary)
                if entry.isDirectory {
                    Text("Double-click to open")
                        .foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("Point to a block for its name, path, size, type, and share of this folder.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if positiveEntries.count > 600 {
                Text("Largest 600 of \(positiveEntries.count.formatted()) shown")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(.bar)
    }

    private func tooltip(for entry: FileEntry) -> String {
        let size = ByteCountFormatter.relief.string(fromByteCount: entry.effectiveSize)
        let files = entry.isDirectory ? " · \(entry.descendantFileCount.formatted()) files" : ""
        let action = entry.isDirectory ? "\nDouble-click to open in Relief." : "\nClick to inspect."
        return "\(entry.name) · \(entry.category.displayName)\n\(size) · \(percentage(for: entry)) of this folder\(files)\(action)"
    }

    private func percentage(for entry: FileEntry) -> String {
        guard scopeTotal > 0 else { return "0%" }
        return (Double(entry.effectiveSize) / Double(scopeTotal)).formatted(
            .percent.precision(.fractionLength(0...1))
        )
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
