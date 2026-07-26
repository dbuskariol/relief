import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(ReliefAppModel.self) private var model
    @Environment(SoftwareUpdateController.self) private var softwareUpdates
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    @AppStorage("scanIncludesHidden") private var scanIncludesHidden = true
    @AppStorage("scanPackages") private var scanPackages = true
    @AppStorage("interface.show-tooltips") private var showsTooltips = true

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(ReliefSettingsCategory.allCases) { category in
                    Button {
                        model.selectedSettingsCategory = category
                    } label: {
                        Label(category.rawValue, systemImage: category.symbol)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                model.selectedSettingsCategory == category
                                    ? Color.accentColor.opacity(0.16)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(
                        model.selectedSettingsCategory == category ? .primary : .secondary
                    )
                    .accessibilityAddTraits(
                        model.selectedSettingsCategory == category ? .isSelected : []
                    )
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .frame(height: 52)
            .background(.bar)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.selectedSettingsCategory.rawValue)
                            .font(.largeTitle.weight(.bold))
                        Text(model.selectedSettingsCategory.subtitle)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    categoryContent
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background(ReliefTheme.background)
        .navigationTitle("Settings")
        .onAppear {
            model.refreshSystemAccess()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshSystemAccess()
            }
        }
    }

    @ViewBuilder
    private var categoryContent: some View {
        switch model.selectedSettingsCategory {
        case .general:
            generalSettings
        case .scanning:
            scanningSettings
        case .permissions:
            permissionSettings
        case .updates:
            updateSettings
        }
    }

    private var generalSettings: some View {
        VStack(spacing: 16) {
            SettingsCard(title: "App") {
                SettingsToggleRow(
                    title: "Show Relief in the menu bar",
                    detail: "Start scans and control an active scan without opening the main window.",
                    systemImage: "menubar.rectangle",
                    isOn: $showsMenuBarExtra
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "Show button and file tooltips",
                    detail: "Show concise Reccy-style help after pointing at controls, file rows, and treemap blocks.",
                    systemImage: "info.bubble",
                    isOn: $showsTooltips
                )
            }

            SettingsCard(title: "Scheduled Cleanup") {
                SettingsValueRow(
                    title: "Background runner",
                    detail: serviceDetail,
                    systemImage: "clock.badge.checkmark"
                ) {
                    HStack(spacing: 10) {
                        if model.scheduledServiceStatus == .requiresApproval {
                            Button("Login Items") {
                                model.openLoginItemsSettings()
                            }
                        }
                        Toggle(
                            "Enabled",
                            isOn: Binding(
                                get: {
                                    model.scheduledServiceStatus == .enabled
                                        || model.scheduledServiceStatus == .requiresApproval
                                },
                                set: { model.setScheduledServiceEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                SettingsDivider()
                Text("macOS owns registration and launch timing. ReliefAgent evaluates due rules with explicit roots and safety limits, then exits.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            SettingsCard(title: "Saved Data") {
                SettingsValueRow(
                    title: "\(model.summaries.count.formatted()) saved scans",
                    detail: "\(ByteCountFormatter.relief.string(fromByteCount: model.summaries.reduce(0) { $0 + $1.storageBytes })) stored locally.",
                    systemImage: "externaldrive.badge.timemachine"
                ) {
                    Button("Show on Dashboard") {
                        model.selectedSection = .dashboard
                    }
                }
            }
        }
    }

    private var scanningSettings: some View {
        VStack(spacing: 16) {
            SettingsCard(title: "Traversal") {
                SettingsToggleRow(
                    title: "Include hidden files",
                    detail: "Include dotfiles and Finder-hidden items in interactive scans.",
                    systemImage: "eye.slash",
                    isOn: $scanIncludesHidden
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "Scan package contents",
                    detail: "Traverse application bundles and other package directories instead of treating them as one item.",
                    systemImage: "shippingbox",
                    isOn: $scanPackages
                )
            }

            SettingsCard(title: "Performance") {
                SettingsValueRow(
                    title: "Bounded concurrent traversal",
                    detail: "Relief automatically uses a bounded worker pool sized for this Mac. Metadata is prefetched and file contents are not read during an ordinary scan.",
                    systemImage: "bolt.fill"
                ) {
                    StateBadge(text: "Automatic", color: .green)
                }
                SettingsDivider()
                SettingsValueRow(
                    title: "Pause and resume",
                    detail: "Pausing preserves the live traversal queue and completed metadata. Resuming continues the same scan.",
                    systemImage: "pause.circle"
                ) {
                    StateBadge(text: "First-class", color: .blue)
                }
            }
        }
    }

    private var permissionSettings: some View {
        VStack(spacing: 16) {
            SettingsCard(title: "System Access") {
                SettingsPermissionRow(
                    title: "Full Disk Access",
                    detail: "Required for complete startup-volume scans, including protected Mail, Messages, Safari, and application data.",
                    systemImage: "externaldrive.badge.person.crop",
                    status: model.fullDiskAccessStatus.hasLikelyFullDiskAccess ? .ready : .notAllowed
                ) {
                    Button("Check Again") {
                        model.refreshSystemAccess()
                    }
                    if !model.fullDiskAccessStatus.hasLikelyFullDiskAccess {
                        Button("System Settings") {
                            model.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            SettingsCard(title: "Folder Access") {
                SettingsValueRow(
                    title: "Selected scan roots",
                    detail: "When you choose a folder or volume, Relief saves its macOS security-scoped bookmark locally so later scans can reuse that authorization.",
                    systemImage: "folder.badge.checkmark"
                ) {
                    StateBadge(text: "Saved locally", color: .green)
                }
                SettingsDivider()
                Text("Full Disk Access is controlled only by macOS and cannot be granted by an app. Relief checks the effective status whenever it becomes active and reports protected locations skipped by a scan.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ReliefCard {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: "hand.raised.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Your file data stays on this Mac")
                            .font(.headline)
                        Text("Relief has no account, analytics, advertising, or upload path for file names, paths, metadata, or scan contents.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var updateSettings: some View {
        VStack(spacing: 16) {
            SettingsCard(title: "Relief") {
                SettingsValueRow(
                    title: "Relief \(appVersion)",
                    detail: softwareUpdates.isConfigured
                        ? "Updates are signed and verified before installation."
                        : "Update signing is not configured in this development build.",
                    systemImage: "app.badge.checkmark"
                ) {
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
        // macOS 26 reports .notFound when this valid bundled service has no
        // Background Task Management record yet. Registration creates it.
        case .notFound: "Not registered"
        @unknown default: "Unknown status"
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown Version"
    }
}

private enum PermissionPresentation {
    case ready
    case notAllowed

    var title: String {
        switch self {
        case .ready: "Ready"
        case .notAllowed: "Not allowed"
        }
    }

    var systemImage: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .notAllowed: "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .notAllowed: .orange
        }
    }
}

private struct SettingsCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            content
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ReliefTheme.border, lineWidth: 0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, 42)
    }
}

private struct SettingsRowDescription: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsValueRow<Control: View>: View {
    let title: String
    let detail: String
    let systemImage: String
    let control: Control

    init(
        title: String,
        detail: String,
        systemImage: String,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            SettingsRowDescription(title: title, detail: detail, systemImage: systemImage)
            control
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let detail: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        SettingsValueRow(title: title, detail: detail, systemImage: systemImage) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

private struct SettingsPermissionRow<Actions: View>: View {
    let title: String
    let detail: String
    let systemImage: String
    let status: PermissionPresentation
    let actions: Actions

    init(
        title: String,
        detail: String,
        systemImage: String,
        status: PermissionPresentation,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.status = status
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 12) {
                SettingsRowDescription(title: title, detail: detail, systemImage: systemImage)
                Label(status.title, systemImage: status.systemImage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(status.color)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(status.title)")
            .accessibilityHint(detail)
            actions
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
