import ReliefCore
import SwiftUI

enum ReliefTheme {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let border = Color(nsColor: .separatorColor).opacity(0.48)
    static let badge = Color(nsColor: .tertiarySystemFill)
    static let raised = Color(nsColor: .underPageBackgroundColor)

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
            LazyVStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    actions
                }
                content
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: 1_140, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ReliefTheme.background)
    }
}

struct ReliefCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(ReliefTheme.panel))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ReliefTheme.border, lineWidth: 1))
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
        ReliefCard {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 210)
        }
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
    }
}

