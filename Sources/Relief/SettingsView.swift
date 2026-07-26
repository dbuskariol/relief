import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(ReliefAppModel.self) private var model
    @Environment(SoftwareUpdateController.self) private var softwareUpdates
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    @AppStorage("scanIncludesHidden") private var scanIncludesHidden = true
    @AppStorage("scanPackages") private var scanPackages = true
    @AppStorage("confirmsTrashMoves") private var confirmsTrashMoves = true

    var body: some View {
        PageScaffold(
            title: "Settings",
            subtitle: "Scanning, automation, privacy, and update preferences"
        ) {
            settingsCard("General", symbol: "gearshape") {
                Toggle("Show Relief in the menu bar", isOn: $showsMenuBarExtra)
                Toggle("Include hidden files in interactive scans", isOn: $scanIncludesHidden)
                Toggle("Scan inside application packages", isOn: $scanPackages)
                Toggle("Confirm manual Trash moves", isOn: $confirmsTrashMoves)
                    .disabled(true)
                Text("Manual Trash confirmation is a safety invariant in Relief 0.1.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsCard("Scheduled Cleanup", symbol: "clock.badge.checkmark") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Background runner")
                            .font(.subheadline.weight(.medium))
                        Text(serviceDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(
                        "Enabled",
                        isOn: Binding(
                            get: { model.scheduledServiceStatus == .enabled },
                            set: { enabled in
                                model.setScheduledServiceEnabled(enabled)
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .disabled(model.scheduledServiceStatus == .notFound)
                }
                Text("macOS owns registration and launch timing. ReliefAgent wakes at a bounded interval, evaluates due rules, respects power policies, and exits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsCard("Disk Access", symbol: "lock.shield") {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Full Disk Access")
                            .font(.subheadline.weight(.medium))
                        Text("Optional. macOS protects Mail, Messages, browser data, and some system folders even when you scan your startup volume.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Text("Relief has no analytics, ads, account, cloud storage, privileged helper, kernel extension, or network path for file names and scan contents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsCard("Saved Data", symbol: "externaldrive.badge.timemachine") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(model.summaries.count.formatted()) saved scans")
                            .font(.subheadline.weight(.medium))
                        Text("\(ByteCountFormatter.relief.string(fromByteCount: model.summaries.reduce(0) { $0 + $1.storageBytes })) stored locally")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show on Dashboard") {
                        model.selectedSection = .dashboard
                    }
                }
            }

            settingsCard("Updates", symbol: "arrow.triangle.2.circlepath") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Relief 0.1.0")
                            .font(.subheadline.weight(.medium))
                        Text(
                            softwareUpdates.isConfigured
                                ? "Signed Sparkle feeds and verification before extraction are required."
                                : "Update signing is not configured in this development build."
                        )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates") {
                        softwareUpdates.checkForUpdates()
                    }
                    .disabled(!softwareUpdates.canCheckForUpdates)
                }
            }
        }
    }

    private var serviceDetail: String {
        switch model.scheduledServiceStatus {
        case .notRegistered: "Not registered"
        case .enabled: "Enabled by macOS"
        case .requiresApproval: "Needs approval in Login Items"
        case .notFound: "The embedded runner is unavailable in this build"
        @unknown default: "Unknown status"
        }
    }

    private func settingsCard<Content: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ReliefCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: symbol)
                    .font(.headline)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
            }
        }
    }
}
