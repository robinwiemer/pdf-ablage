import AppKit
import Combine
import Sparkle

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = UserDefaults.standard.object(forKey: "PDFAblageAutomaticUpdates") as? Bool ?? true
    private var controller: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?
    private var timer: Timer?
    private var startupError: Error?
    var prepareForRelaunch: (() -> Void)?

    func start() {
        guard controller == nil,
              Bundle.main.bundleURL.pathExtension == "app",
              !ProcessInfo.processInfo.arguments.contains("--snapshot"),
              !ProcessInfo.processInfo.arguments.contains("--ui-test-storage") else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheckForUpdates = updater.canCheckForUpdates }
        }
        do { try controller.updater.start() }
        catch { startupError = error; canCheckForUpdates = true; return }
        timer = Timer.scheduledTimer(withTimeInterval: 4 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkInBackground() }
        }
        Task { checkInBackground() }
    }

    func checkForUpdates() {
        if let startupError {
            let alert = NSAlert()
            alert.messageText = "Updates konnten nicht gestartet werden"
            alert.informativeText = startupError.localizedDescription
            alert.runModal()
        } else {
            controller?.updater.checkForUpdates()
        }
    }

    private func checkInBackground() {
        guard automaticallyChecksForUpdates, let updater = controller?.updater, updater.canCheckForUpdates else { return }
        updater.checkForUpdatesInBackground()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        automaticallyChecksForUpdates = enabled
        UserDefaults.standard.set(enabled, forKey: "PDFAblageAutomaticUpdates")
        if enabled { checkInBackground() }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // Older signed feeds point to the GitHub asset API, which defaults to JSON.
        guard let repository = Bundle.main.object(forInfoDictionaryKey: "PDFAblageGitHubRepository") as? String else { return }
        let prefix = "https://api.github.com/repos/\(repository)/releases/assets/"
        guard let url = request.url, url.absoluteString.hasPrefix(prefix),
              let assetID = Int64(url.absoluteString.dropFirst(prefix.count)), assetID > 0 else { return }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { prepareForRelaunch?() }
}
