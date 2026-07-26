import ReliefCore
import SwiftUI

struct HistoryView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        PageScaffold(
            title: "History",
            subtitle: "An on-device audit trail of cleanup previews and completed Trash moves"
        ) {
            if model.cleanupHistory.isEmpty {
                EmptyWorkspace(
                    symbol: "clock.arrow.circlepath",
                    title: "No cleanup runs",
                    message: "Rule previews and cleanup results appear here. Saved scan history remains on Dashboard."
                )
            } else {
                ForEach(model.cleanupHistory) { run in
                    ReliefCard {
                        HStack(alignment: .top, spacing: 13) {
                            Image(systemName: symbol(for: run.status))
                                .font(.title2)
                                .foregroundStyle(color(for: run.status))
                                .frame(width: 38, height: 38)
                                .background(color(for: run.status).opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(run.ruleName)
                                        .font(.headline)
                                    StateBadge(text: run.status.rawValue.capitalized, color: color(for: run.status))
                                }
                                Text("\(run.processedItems.formatted()) of \(run.matchedItems.formatted()) items · \(ByteCountFormatter.relief.string(fromByteCount: run.reclaimedBytes))")
                                    .foregroundStyle(.secondary)
                                if let message = run.messages.first {
                                    Text(message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(run.finishedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func color(for status: CleanupRunStatus) -> Color {
        switch status {
        case .previewed: .blue
        case .completed: .green
        case .partial: .orange
        case .failed: .red
        }
    }

    private func symbol(for status: CleanupRunStatus) -> String {
        switch status {
        case .previewed: "eye.fill"
        case .completed: "checkmark.circle.fill"
        case .partial: "exclamationmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }
}

