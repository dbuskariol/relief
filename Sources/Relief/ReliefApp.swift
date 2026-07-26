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
                .frame(minWidth: 1_040, minHeight: 680)
        }
        .defaultSize(width: 1_240, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Scan…") {
                    model.chooseAndScan()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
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
                    .disabled(model.selectedSnapshot == nil || model.isFindingDuplicates)
            }
        }

        MenuBarExtra(isInserted: $showsMenuBarExtra) {
            ReliefMenuBarView()
                .environment(model)
                .environment(softwareUpdates)
        } label: {
            if model.isScanning {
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
                .frame(width: 720, height: 590)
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
                Image(systemName: model.isScanning ? "viewfinder.circle.fill" : "square.3.layers.3d")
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
                    Text("\(progress.itemCount.formatted()) items · \(ByteCountFormatter.relief.string(fromByteCount: progress.totalAllocatedSize))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                .help("Check for Updates")
            }
        }
        .padding(16)
        .frame(width: 310)
    }

    private var statusText: String {
        if model.isScanning { return "Scanning \(model.scanProgress?.currentPath ?? "")" }
        if let latest = model.summaries.first {
            return "Last scan \(latest.finishedAt.formatted(.relative(presentation: .named)))"
        }
        return "Ready to scan"
    }
}

