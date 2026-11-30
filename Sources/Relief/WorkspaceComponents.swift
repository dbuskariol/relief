import ReliefCore
import SwiftUI

enum ReliefTheme {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let border = Color(nsColor: .separatorColor).opacity(0.45)
    static let badge = Color(nsColor: .tertiarySystemFill)

    static func color(for category: FileCategory) -> Color {
        switch category {
        case .folder: .cyan
        case .application: .indigo
        case .archive: .orange
        case .audio: .pink
        case .code: .mint
        case .document: .blue
        case .image: .purple
        case .movie: .red
        case .system: .gray
        case .other: .teal
        }
    }

    static func color(for period: FileActivityPeriod) -> Color {
        switch period {
        case .thisWeek: .mint
        case .thisMonth: .cyan
        case .oneToSixMonths: .blue
        case .sixToTwelveMonths: .orange
        case .overAYear: .red
        }
    }
}

struct PageScaffold<Actions: View, Content: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    init(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 16) {
                    PageHeading(title: title, subtitle: subtitle)
                    actions
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                content
            }
            .padding(28)
            .frame(maxWidth: 1_160)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(ReliefTheme.background)
    }
}

struct WorkspaceHeader<Actions: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var actions: Actions

    init(
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            PageHeading(title: title, subtitle: subtitle)
            actions
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(28)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .background(ReliefTheme.background)
    }
}

private struct PageHeading: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(subtitle)
                .font(.title3)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct ReliefCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(ReliefTheme.border, lineWidth: 0.5)
            }
    }
}

struct StatPanel: View {
    var title: String
    var value: String
    var detail: String?
    var symbol: String
    var tint: Color = .accentColor

    var body: some View {
        ReliefCard {
            HStack(spacing: 13) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .foregroundStyle(tint)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}

struct EmptyWorkspace: View {
    var symbol: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 58, height: 58)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 440)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(ReliefTheme.background)
    }
}

struct StateBadge: View {
    var text: String
    var color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.13), in: Capsule())
    }
}

struct SectionHeader: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SystemAccessNotice: View {
    var detail: String
    var review: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: "lock.shield")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Full Disk Access needs attention")
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Review Permissions", action: review)
        }
        .padding(16)
        .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.orange.opacity(0.25), lineWidth: 0.5)
        }
    }
}

struct SizeBar: View {
    var value: Int64
    var total: Int64
    var color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(ReliefTheme.badge)
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(3, proxy.size.width * min(max(Double(value) / Double(max(total, 1)), 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityLabel("\(ByteCountFormatter.relief.string(fromByteCount: value)) of \(ByteCountFormatter.relief.string(fromByteCount: total))")
    }
}

struct EntryIcon: View {
    var entry: FileEntry

    var body: some View {
        Image(systemName: entry.isDirectory ? "folder.fill" : entry.category.symbol)
            .foregroundStyle(ReliefTheme.color(for: entry.category))
            .frame(width: 18)
            .accessibilityHidden(true)
    }
}
