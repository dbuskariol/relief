import ReliefCore
import SwiftUI

struct ContentView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            ReliefSidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 270)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .background(ReliefTheme.background)
        .alert("Relief", isPresented: errorAlertBinding) {
            Button("OK") {
                model.errorMessage = nil
            }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert("Move Items to Trash?", isPresented: cleanupAlertBinding) {
            Button("Cancel", role: .cancel) {
                model.pendingCleanup = nil
            }
            Button("Move to Trash", role: .destructive) {
                model.confirmPendingCleanup()
            }
        } message: {
            if let pending = model.pendingCleanup {
                Text("\(pending.candidates.count.formatted()) items using \(ByteCountFormatter.relief.string(fromByteCount: pending.candidates.reduce(0) { $0 + $1.effectiveSize })) will be moved to Trash. You can restore them from Trash until it is emptied.")
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.callout)
                    Button {
                        model.notice = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(ReliefTheme.border))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.notice)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selectedSection {
        case .dashboard: DashboardView()
        case .scan: ScanView()
        case .explore: ExploreView()
        case .insights: InsightsView()
        case .cleanup: CleanupView()
        case .automations: AutomationsView()
        case .history: HistoryView()
        case .settings: SettingsView()
        }
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { shown in
                if !shown {
                    model.errorMessage = nil
                }
            }
        )
    }

    private var cleanupAlertBinding: Binding<Bool> {
        Binding(
            get: { model.pendingCleanup != nil },
            set: { shown in
                if !shown { model.pendingCleanup = nil }
            }
        )
    }
}

private struct ReliefSidebar: View {
    @Environment(ReliefAppModel.self) private var model

    private var primarySections: [AppSection] {
        AppSection.allCases.filter { $0 != .settings }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                ForEach(primarySections) { section in
                    sidebarButton(section)
                }
            }
            .padding(.horizontal, 9)
            .padding(.top, 8)

            Spacer(minLength: 12)

            if let snapshot = model.selectedSnapshot {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Current scan", systemImage: "internaldrive")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(snapshot.displayName)
                        .font(.caption)
                        .lineLimit(1)
                    HStack {
                        Text(ByteCountFormatter.relief.string(fromByteCount: snapshot.totalSize))
                        Spacer()
                        Text("\(snapshot.fileCount.formatted()) files")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(ReliefTheme.badge.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
            }

            Divider()
            sidebarButton(.settings)
                .padding(.horizontal, 9)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sidebarButton(_ section: AppSection) -> some View {
        let selected = model.selectedSection == section
        return Button {
            model.selectedSection = section
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.symbol)
                    .frame(width: 17)
                Text(section.rawValue)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if section == .scan, model.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Scan in progress")
                }
            }
            .font(.body)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(
                selected ? Color.accentColor : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
