import AppKit
import Foundation
import Observation
import Sparkle

/// Inline software update lifecycle presented inside macOS Settings -> About.
public enum MacUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(version: String, build: String)
    case downloading(version: String, progress: Double?)
    case extracting(version: String, progress: Double?)
    case readyToInstall(version: String)
    case installing
    case error(String)
}

/// Manages Sparkle 2 updates strictly through inline SwiftUI controls without popup dialogs.
@MainActor
@Observable
public final class MacAppUpdater {
    public private(set) var state: MacUpdateState = .idle
    public var automaticallyChecksForUpdates: Bool {
        didSet {
            if let updater, updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            }
        }
    }

    public var hasUpdateBadge: Bool {
        switch state {
        case .available, .readyToInstall:
            return true
        case .idle, .checking, .upToDate, .downloading, .extracting, .installing, .error:
            return false
        }
    }

    public var isInfoOnlyUpdate: Bool {
        driver?.isInformationOnly == true && driver?.pendingInfoURL != nil
    }

    public private(set) var canStartCheck: Bool = false

    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var driver: InlineSparkleUserDriver?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    public init() {
        let automaticDefault = (Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool) ?? true
        self.automaticallyChecksForUpdates = automaticDefault

        let driver = InlineSparkleUserDriver { [weak self] newState in
            self?.state = newState
        }
        self.driver = driver

        let updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: driver,
            delegate: nil
        )
        updater.automaticallyDownloadsUpdates = false
        updater.sendsSystemProfile = false

        do {
            try updater.start()
            self.updater = updater
            self.canStartCheck = updater.canCheckForUpdates
            self.canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                let canCheck = change.newValue
                Task { @MainActor [weak self] in
                    guard let self, let canCheck else { return }
                    self.canStartCheck = canCheck
                }
            }
            let persistedAutomatic = updater.automaticallyChecksForUpdates
            if self.automaticallyChecksForUpdates != persistedAutomatic {
                self.automaticallyChecksForUpdates = persistedAutomatic
            }
        } catch {
            self.state = .error(error.localizedDescription)
        }
    }

    public func clearTransientStatus() {
        switch state {
        case .upToDate, .error:
            state = .idle
        case .idle, .checking, .available, .downloading, .extracting, .readyToInstall, .installing:
            break
        }
    }

    public func checkForUpdates() {
        guard let updater else { return }
        guard updater.canCheckForUpdates else { return }
        driver?.didCancelDownload = false
        state = .checking
        updater.checkForUpdates()
    }

    public func checkInBackgroundIfEnabled() {
        guard automaticallyChecksForUpdates, let updater, updater.canCheckForUpdates else {
            return
        }
        updater.checkForUpdatesInBackground()
    }

    public func startDownload() {
        guard let driver else { return }
        if driver.isInformationOnly {
            if let infoURL = driver.pendingInfoURL {
                NSWorkspace.shared.open(infoURL)
            }
            driver.replyToPendingUpdate(.dismiss)
            state = .idle
            return
        }
        guard driver.hasPendingUpdateReply else { return }
        driver.didCancelDownload = false
        driver.resetTransferCounters()
        state = .downloading(version: driver.pendingVersion, progress: nil)
        driver.replyToPendingUpdate(.install)
    }

    public func cancelCheckOrDownload() {
        driver?.cancelActiveOperation()
    }

    public func installAndRelaunch() {
        guard let driver else { return }
        state = .installing
        if driver.hasPendingInstallReply {
            driver.replyToPendingInstall(.install)
        } else if driver.hasPendingUpdateReply {
            driver.replyToPendingUpdate(.install)
        }
    }
}

@MainActor
private final class InlineSparkleUserDriver: NSObject, SPUUserDriver {
    private let onStateChange: @MainActor (MacUpdateState) -> Void

    private var currentState: MacUpdateState = .idle
    private var checkCancellation: (() -> Void)?
    private var downloadCancellation: (() -> Void)?
    private var pendingUpdateReply: ((SPUUserUpdateChoice) -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?

    private(set) var pendingVersion: String = ""
    private(set) var pendingBuild: String = ""
    private(set) var pendingInfoURL: URL?
    private(set) var isInformationOnly = false
    var didCancelDownload = false

    private var expectedBytes: UInt64 = 0
    private var receivedBytes: UInt64 = 0

    init(onStateChange: @escaping @MainActor (MacUpdateState) -> Void) {
        self.onStateChange = onStateChange
        super.init()
    }

    var hasPendingUpdateReply: Bool {
        pendingUpdateReply != nil
    }

    var hasPendingInstallReply: Bool {
        pendingInstallReply != nil
    }

    func resetTransferCounters() {
        expectedBytes = 0
        receivedBytes = 0
    }

    func replyToPendingUpdate(_ choice: SPUUserUpdateChoice) {
        let reply = pendingUpdateReply
        pendingUpdateReply = nil
        reply?(choice)
    }

    func replyToPendingInstall(_ choice: SPUUserUpdateChoice) {
        let reply = pendingInstallReply
        pendingInstallReply = nil
        reply?(choice)
    }

    func cancelActiveOperation() {
        if let checkCancellation {
            self.checkCancellation = nil
            didCancelDownload = true
            checkCancellation()
            publish(.idle)
            return
        }
        if let downloadCancellation {
            self.downloadCancellation = nil
            didCancelDownload = true
            downloadCancellation()
            publish(.idle)
        }
    }

    private func publish(_ newState: MacUpdateState) {
        currentState = newState
        onStateChange(newState)
    }

    private func clearPendingHandlers() {
        checkCancellation = nil
        downloadCancellation = nil
        pendingUpdateReply = nil
        pendingInstallReply = nil
    }

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        checkCancellation = cancellation
        didCancelDownload = false
        publish(.checking)
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        checkCancellation = nil
        pendingVersion = appcastItem.displayVersionString
        pendingBuild = appcastItem.versionString
        pendingInfoURL = appcastItem.infoURL
        isInformationOnly = appcastItem.isInformationOnlyUpdate
        pendingUpdateReply = reply

        if state.stage == .installing {
            publish(.readyToInstall(version: pendingVersion))
        } else {
            publish(.available(version: pendingVersion, build: pendingBuild))
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        checkCancellation = nil
        acknowledgement()
        switch currentState {
        case .available, .readyToInstall:
            break
        default:
            publish(.upToDate)
        }
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let wasCancelled = didCancelDownload
        didCancelDownload = false
        clearPendingHandlers()
        acknowledgement()
        if wasCancelled {
            publish(.idle)
        } else {
            publish(.error(error.localizedDescription))
        }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        downloadCancellation = cancellation
        resetTransferCounters()
        didCancelDownload = false
        publish(.downloading(version: pendingVersion, progress: nil))
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedBytes = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedBytes &+= length
        guard expectedBytes > 0 else {
            publish(.downloading(version: pendingVersion, progress: nil))
            return
        }
        let fraction = min(max(Double(receivedBytes) / Double(expectedBytes), 0.0), 1.0)
        publish(.downloading(version: pendingVersion, progress: fraction))
    }

    func showDownloadDidStartExtractingUpdate() {
        downloadCancellation = nil
        publish(.extracting(version: pendingVersion, progress: nil))
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        let clamped = min(max(progress, 0.0), 1.0)
        publish(.extracting(version: pendingVersion, progress: clamped))
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        downloadCancellation = nil
        pendingInstallReply = reply
        publish(.readyToInstall(version: pendingVersion))
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        publish(.installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        clearPendingHandlers()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        clearPendingHandlers()
        switch currentState {
        case .checking, .downloading, .extracting, .installing:
            publish(.idle)
        case .idle, .upToDate, .available, .readyToInstall, .error:
            break
        }
    }
}
