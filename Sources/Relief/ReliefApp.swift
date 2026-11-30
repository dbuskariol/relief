import SwiftUI

@main
struct ReliefApp: App {
    @State private var model = ReliefAppModel()
    @State private var softwareUpdates = SoftwareUpdateController()
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true

    var body: some Scene {
        Window("Relief", id: "main") {
            ContentView()
                .environment(model)
                .environment(softwareUpdates)
                .frame(minWidth: 940, minHeight: 680)
        }
        .defaultSize(width: 1_080, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Scan…") {
                    model.chooseAndScan()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
                Button(model.isScanPaused ? "Resume Scan" : "Pause Scan") {
                    if model.isScanPaused {
                        model.resumeScan()
                    } else {
                        model.pauseScan()
                    }
                }
                .disabled(!model.isScanPaused && !model.canPauseScan)
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Cancel Scan") {
                    model.cancelScan()
                }
                .disabled(!model.isScanning)
                .keyboardShortcut(".", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Divider()
                Button("Dashboard") { model.selectedSection = .dashboard }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Explore") { model.selectedSection = .explore }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Insights") { model.selectedSection = .insights }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Cleanup") { model.selectedSection = .cleanup }
                    .keyboardShortcut("4", modifiers: .command)
            }
            CommandMenu("Scan") {
                Button("Scan Folder or Volume…") { model.chooseAndScan() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Find Duplicates") { model.findDuplicates() }
                    .disabled(!model.hasSelectedScan || model.isFindingDuplicates)
            }
        }

        MenuBarExtra(isInserted: $showsMenuBarExtra) {
            ReliefMenuBarView()
                .environment(model)
                .environment(softwareUpdates)
        } label: {
            if model.isScanPaused {
                Label("Scan Paused", systemImage: "pause.circle.fill")
            } else if model.isScanning {
                Label("Scanning", systemImage: "viewfinder.circle.fill")
            } else {
                Label("Relief", systemImage: "square.3.layers.3d")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .environment(softwareUpdates)
                .frame(width: 720, height: 620)
        }
    }
}

private struct ReliefMenuBarView: View {
    @Environment(ReliefAppModel.self) private var model
    @Environment(SoftwareUpdateController.self) private var softwareUpdates
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: statusSymbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Relief")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let progress = model.scanProgress, model.isScanning {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView()
                        .opacity(model.isScanPaused ? 0.45 : 1)
                    Text("\(progress.itemCount.formatted()) items · \(ByteCountFormatter.relief.string(fromByteCount: progress.totalAllocatedSize))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        if model.isScanPaused || model.canPauseScan {
                            Button {
                                if model.isScanPaused {
                                    model.resumeScan()
                                } else {
                                    model.pauseScan()
                                }
                            } label: {
                                Label(
                                    model.isScanPaused ? "Resume" : "Pause",
                                    systemImage: model.isScanPaused ? "play.fill" : "pause.fill"
                                )
                            }
                        }
                        Button("Cancel", role: .destructive) {
                            model.cancelScan()
                        }
                    }
                }
            } else if let latest = model.summaries.first {
                HStack {
                    Label("\(latest.fileCount.formatted()) items", systemImage: "doc.on.doc")
                    Spacer()
                    Text(ByteCountFormatter.relief.string(fromByteCount: latest.totalSize))
                        .monospacedDigit()
                }
                .font(.caption)
            }

            Divider()
            Button {
                model.chooseAndScan()
            } label: {
                Label("New Scan…", systemImage: "viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            HStack {
                Button("Open Relief") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button {
                    softwareUpdates.checkForUpdates()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .disabled(!softwareUpdates.canCheckForUpdates)
                .accessibilityLabel("Check for Updates")
                .help("Check for Updates")
            }
        }
        .padding(16)
        .frame(width: 310)
    }

    private var statusText: String {
        if model.isScanPaused { return "Scan paused" }
        if model.scanLifecycle == .cancelling { return "Stopping scan" }
        if model.isScanning { return "Scanning \(model.scanProgress?.currentPath ?? "")" }
        if let latest = model.summaries.first {
            return "Last scan \(latest.finishedAt.formatted(.relative(presentation: .named)))"
        }
        return "Ready to scan"
    }

    private var statusSymbol: String {
        if model.isScanPaused { return "pause.circle.fill" }
        if model.isScanning { return "viewfinder.circle.fill" }
        return "square.3.layers.3d"
    }
}
