import Observation
import Sparkle

@MainActor
@Observable
final class SoftwareUpdateController {
    @ObservationIgnored private let controller: SPUStandardUpdaterController
    let isConfigured: Bool

    init() {
        let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        isConfigured = publicKey.map {
            $0 != "REPLACE_WITH_RELIEF_SPARKLE_PUBLIC_KEY" && $0.count >= 40
        } ?? false
        controller = SPUStandardUpdaterController(
            startingUpdater: isConfigured,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    var canCheckForUpdates: Bool {
        isConfigured && controller.updater.canCheckForUpdates
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
