import ReliefCore
import SwiftUI

struct ScanView: View {
    @Environment(ReliefAppModel.self) private var model

    var body: some View {
        PageScaffold(
            title: scanTitle,
            subtitle: scanSubtitle,
            actions: {
                if model.isScanning {
                    if model.isScanPaused {
                        Button {
                            model.resumeScan()
                        } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    } else if model.canPauseScan {
                        Button {
                            model.pauseScan()
                        } label: {
                            Label("Pause", systemImage: "pause.fill")
                        }
                    }
                    Button(role: .destructive) {
                        model.cancelScan()
                    } label: {
                        Label("Cancel", systemImage: "xmark")
                    }
                    .disabled(model.scanLifecycle == .cancelling)
                } else {
                    Button {
                        model.chooseAndScan()
                    } label: {
                        Label("Choose Folder…", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        ) {
            if !model.fullDiskAccessStatus.hasLikelyFullDiskAccess {
                SystemAccessNotice(
                    detail: "Selected folders remain available through saved authorization, but complete startup-volume scans require Full Disk Access."
                ) {
                    model.showSettings(.permissions)
                }
            }

            if model.isScanning, let progress = model.scanProgress {
                ReliefCard {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 14) {
                            Image(systemName: model.isScanPaused ? "pause.circle.fill" : "viewfinder.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(model.isScanPaused ? Color.orange : Color.accentColor)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(progressTitle(progress))
                                    .font(.title3.weight(.semibold))
                                Text(progress.currentPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 20)
                            if let fraction = progress.fractionCompleted {
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(progressLabel(progress, fraction: fraction))
                                        .font(.headline.monospacedDigit())
                                    if let remaining = progress.estimatedTimeRemaining {
                                        Text("About \(remainingLabel(remaining)) remaining")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        Group {
                            if let fraction = progress.fractionCompleted {
                                ProgressView(value: fraction)
                                    .accessibilityValue(
                                        "\(Int((fraction * 100).rounded())) percent"
                                    )
                            } else {
                                ProgressView()
                            }
                        }
                        .progressViewStyle(.linear)
                        .opacity(model.isScanPaused ? 0.45 : 1)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                            StatPanel(title: "Items", value: progress.itemCount.formatted(), symbol: "doc.on.doc", tint: .blue)
                            StatPanel(
                                title: "Logical size",
                                value: ByteCountFormatter.relief.string(fromByteCount: progress.totalLogicalSize),
                                symbol: "ruler",
                                tint: .purple
                            )
                            StatPanel(
                                title: "On disk",
                                value: ByteCountFormatter.relief.string(fromByteCount: progress.totalAllocatedSize),
                                symbol: "internaldrive",
                                tint: .cyan
                            )
                            StatPanel(
                                title: "Elapsed",
                                value: "\(progress.elapsed.formatted(.number.precision(.fractionLength(1))))s",
                                symbol: "timer",
                                tint: .mint
                            )
                        }
                    }
                }
                ReliefCard {
                    Label(
                        "Duplicate content hashes are intentionally deferred until you request duplicate analysis. This keeps the primary scan fast and minimizes disk reads.",
                        systemImage: "bolt.fill"
                    )
                    .foregroundStyle(.secondary)
                }
            } else {
                EmptyWorkspace(
                    symbol: "viewfinder",
                    title: "Ready to map your storage",
                    message: "Relief reads names, sizes, dates, and file types in one metadata pass. Ordinary scans never hash or open file contents.",
                    actionTitle: "Choose a Folder or Volume…",
                    action: model.chooseAndScan
                )
                if !model.volumes.isEmpty {
                    SectionHeader(title: "Mounted Volumes")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                        ForEach(model.volumes) { volume in
                            Button {
                                model.startScan(url: volume.url)
                            } label: {
                                HStack {
                                    Image(systemName: volume.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading) {
                                        Text(volume.name)
                                            .foregroundStyle(.primary)
                                        Text("\(ByteCountFormatter.relief.string(fromByteCount: volume.available)) free")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(14)
                                .background(ReliefTheme.panel, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(ReliefTheme.border))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var scanTitle: String {
        switch model.scanLifecycle {
        case .idle: "New Scan"
        case .running: "Scanning"
        case .paused: "Scan Paused"
        case .cancelling: "Stopping Scan"
        }
    }

    private var scanSubtitle: String {
        switch model.scanLifecycle {
        case .idle: "Choose a folder or mounted volume to map."
        case .running: "Reading prefetched file metadata with bounded concurrent workers."
        case .paused: "Traversal state is preserved; resume to continue the same scan."
        case .cancelling: "Finishing active metadata calls and releasing resources."
        }
    }

    private func progressTitle(_ progress: ScanProgress) -> String {
        if model.isScanPaused {
            return "Paused at \(progress.itemCount.formatted()) items"
        }
        switch progress.phase {
        case .mapping:
            return "Mapping \(progress.itemCount.formatted()) items"
        case .finalizing:
            return "Finalizing \(progress.itemCount.formatted()) items"
        case .saving:
            return "Saving scan"
        case .indexing:
            return "Preparing Explore"
        }
    }

    private func progressLabel(_ progress: ScanProgress, fraction: Double) -> String {
        let percent = Int((fraction * 100).rounded())
        switch progress.phase {
        case .mapping:
            return "Estimated \(percent)% mapped"
        case .finalizing:
            return "\(percent)% finalized"
        case .saving:
            return "\(percent)% saved"
        case .indexing:
            return "\(percent)% prepared"
        }
    }

    private func remainingLabel(_ interval: TimeInterval) -> String {
        let seconds = max(Int(interval.rounded(.up)), 1)
        if seconds < 60 {
            return "\(seconds)s"
        }
        if seconds < 3_600 {
            return "\(Int(ceil(Double(seconds) / 60)))m"
        }
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }
}
