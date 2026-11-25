import AppKit
import Combine
import PDFAblageCore
import Sparkle

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = UserDefaults.standard.object(forKey: "PDFAblageAutomaticUpdates") as? Bool ?? true
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var connectionError: String?
    @Published var showConnection = false
    private var controller: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?
    private var timer: Timer?
    private var feedURL: URL?
    private var downloadToken: String?
    private var isPreparing = false
    private var didPresentAuthenticationError = false
    private var startupError: Error?
    var prepareForRelaunch: (() -> Void)?
    var repository: String { Bundle.main.object(forInfoDictionaryKey: "PDFAblageGitHubRepository") as? String ?? "robinwiemer/pdf-ablage" }

    func start() {
        guard controller == nil,
              Bundle.main.bundleURL.pathExtension == "app",
              !ProcessInfo.processInfo.arguments.contains("--snapshot"),
              !ProcessInfo.processInfo.arguments.contains("--ui-test-storage") else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheckForUpdates = updater.canCheckForUpdates && self?.isPreparing == false }
        }
        do { isConnected = try GitHubCredential.read(repository: repository) != nil }
        catch { connectionError = error.localizedDescription }
        do { try controller.updater.start() }
        catch { startupError = error; canCheckForUpdates = true }
        // Private asset IDs change with each release. Resolve them before every
        // check, rather than using Sparkle's scheduler with a static feed URL.
        timer = Timer.scheduledTimer(withTimeInterval: 4 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.check(userInitiated: false) }
        }
        if isConnected { Task { await check(userInitiated: false) } }
    }

    func checkForUpdates() {
        if let startupError {
            let alert = NSAlert()
            alert.messageText = "Updates konnten nicht gestartet werden"
            alert.informativeText = startupError.localizedDescription
            alert.runModal()
        } else { Task { await check(userInitiated: true) } }
    }

    private func check(userInitiated: Bool) async {
        guard !isPreparing, let updater = controller?.updater, updater.canCheckForUpdates else { return }
        guard userInitiated || automaticallyChecksForUpdates else { return }
        isPreparing = true; canCheckForUpdates = false
        defer { isPreparing = false; canCheckForUpdates = updater.canCheckForUpdates }
        do {
            if let startupError { throw startupError }
            guard let token = try GitHubCredential.read(repository: repository) else {
                isConnected = false
                if userInitiated { showConnection = true }
                return
            }
            let client = try GitHubUpdateClient(repository: repository)
            let assetURL = try await client.latestFeedURL(token: token)
            feedURL = try await client.resolveFeedDownloadURL(assetURL, token: token)
            downloadToken = token
            updater.httpHeaders = nil
            if userInitiated { updater.checkForUpdates() } else { updater.checkForUpdatesInBackground() }
        } catch {
            if case GitHubUpdateError.invalidToken = error {
                isConnected = false; connectionError = error.localizedDescription
                if userInitiated || !didPresentAuthenticationError {
                    didPresentAuthenticationError = true
                    showConnection = true
                }
            } else if userInitiated {
                let alert = NSAlert()
                alert.messageText = "Updates konnten nicht geprüft werden"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    func connect(token: String) async {
        guard !isConnecting else { return }
        isConnecting = true; connectionError = nil
        defer { isConnecting = false }
        do {
            let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            try await GitHubUpdateClient(repository: repository).validateAccess(token: token)
            try GitHubCredential.save(token, repository: repository)
            isConnected = true; showConnection = false; didPresentAuthenticationError = false
            await check(userInitiated: false)
        } catch { connectionError = error.localizedDescription }
    }

    func disconnect() {
        do {
            try GitHubCredential.delete(repository: repository)
            controller?.updater.httpHeaders = nil
            downloadToken = nil
            feedURL = nil; isConnected = false; connectionError = nil
        } catch { connectionError = error.localizedDescription }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        automaticallyChecksForUpdates = enabled
        UserDefaults.standard.set(enabled, forKey: "PDFAblageAutomaticUpdates")
        if enabled { Task { await check(userInitiated: false) } }
    }

    func feedURLString(for updater: SPUUpdater) -> String? { feedURL?.absoluteString }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        let prefix = "https://api.github.com/repos/\(repository)/releases/assets/"
        guard let url = request.url, url.absoluteString.hasPrefix(prefix),
              Int64(url.absoluteString.dropFirst(prefix.count)) != nil, let token = downloadToken else { return }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { prepareForRelaunch?() }
}
