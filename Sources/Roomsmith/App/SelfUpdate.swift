import AppKit
import RoomsmithCore
import SwiftUI

/// Updates from this repository's GitHub releases: a check at launch and about once a day, a question when there is a
/// newer version, and on request the install (see `SelfUpdateInstaller`). Test runs, CI and the unbundled binary never
/// go online and never ask. Agents reach it through `AgentUpdateBridge`.
@MainActor
final class SelfUpdate: AgentUpdateBridge {
    static let shared = SelfUpdate()

    /// `AppDefaults.store` keys. The automatic check is on unless the user switched it off.
    static let automaticKey = "update.automatic"
    private static let skippedKey = "update.skippedVersion"
    private static let lastCheckKey = "update.lastCheck"

    static var isDisabled: Bool {
        AppDefaults.isTestMode || AgentPaths.isTestProcess || ProcessInfo.processInfo.environment["CI"] != nil
    }

    /// What is under way; there is never more than one check, question or install at a time.
    private enum Phase: Equatable { case idle, checking, waiting(String), asking, downloading(String) }

    private weak var delegate: AppDelegate?
    private var started = false
    private var phase = Phase.idle
    /// A manual check was asked for while an automatic one was running: that one reports its result.
    private var manualRequested = false
    /// "Later": not asked again before the next launch.
    private var postponed: String?
    /// A failed check is tried again soon (`UpdateLogic.retryDelay`).
    private var lastFailure: Date?
    private weak var statusModel: AppModel?
    private var downloadStatus: String?
    /// The newest release the last successful check found.
    private var found: UpdateLogic.Release?
    /// Why the last install did not happen (`app.check_update`).
    private var lastError: String?
    /// Client and version pairs that were already told about an update in this run.
    private var noticed: Set<String> = []
    /// Drives the update button in the status bar.
    let notice = UpdateNotice()

    private let current: String?
    private let disabled: Bool
    private let fetch: @Sendable (String) async throws -> UpdateLogic.Release
    /// Shows a message instead of the alert (tests).
    private let notify: (@MainActor (String, String) -> Void)?

    private static var bundleVersion: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    init(version: String? = SelfUpdate.bundleVersion, disabled: Bool = SelfUpdate.isDisabled,
         fetch: @escaping @Sendable (String) async throws -> UpdateLogic.Release = {
             try await SelfUpdateInstaller.latestRelease(current: $0)
         },
         notify: (@MainActor (String, String) -> Void)? = nil) {
        current = version
        self.disabled = disabled
        self.fetch = fetch
        self.notify = notify
    }

    private var automatic: Bool { AppDefaults.store.object(forKey: Self.automaticKey) as? Bool ?? true }

    func start(_ delegate: AppDelegate) {
        guard !started else { return }
        started = true
        self.delegate = delegate
        guard !disabled, current != nil else { return }
        Task {
            if automatic { await check(manual: false) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(UpdateLogic.retryDelay))
                let last = AppDefaults.store.object(forKey: Self.lastCheckKey) as? Date
                if automatic, UpdateLogic.isDue(lastCheck: last, lastFailure: lastFailure, now: Date()) {
                    await check(manual: false)
                }
            }
        }
    }

    /// "Check for Updates…" in the app menu. Always answers, also while something is already under way.
    func checkManually() {
        guard !disabled else { return }
        guard current != nil else {
            say("Updates are not available", "This copy of Roomsmith has no version number.", page: UpdateLogic.releasesPage)
            return
        }
        switch phase {
        case .idle: Task { await check(manual: true) }
        case .checking: manualRequested = true
        case .waiting(let version): sayWaiting(version)
        case .asking: break  // the question is on screen
        case .downloading(let version):
            say("Roomsmith \(version) is being downloaded", "It is installed as soon as the download is complete.")
        }
    }

    private func check(manual: Bool) async {
        guard let current else { return }
        guard phase == .idle else {
            if manual { manualRequested = true }
            return
        }
        phase = .checking
        manualRequested = false
        let result: Result<UpdateLogic.Release, Error>
        do { result = .success(try await fetch(current)) }
        catch { result = .failure(error) }
        let manual = manual || manualRequested
        switch result {
        case .failure:
            phase = .idle
            lastFailure = Date()
            if manual { say("Could not check for updates", "GitHub could not be reached. Try again later.") }
        case .success(let release):
            lastFailure = nil
            remember(release)
            AppDefaults.store.set(Date(), forKey: Self.lastCheckKey)
            switch UpdateLogic.decide(latest: release.version, current: current,
                                      skipped: AppDefaults.store.string(forKey: Self.skippedKey),
                                      postponed: postponed, manual: manual) {
            case .offer:
                phase = .waiting(release.version)
                if manual, hasSheet { sayWaiting(release.version) }
                // Never on top of another dialog.
                while NSApp.modalWindow != nil || hasSheet { try? await Task.sleep(for: .seconds(1)) }
                phase = .asking
                onRunLoop { self.ask(release, current: current, manual: manual) }
            case .upToDate:
                phase = .idle
                if manual { say("Roomsmith is up to date", "Version \(current) is the newest release.") }
            case .quiet:
                phase = .idle
            }
        }
    }

    private func remember(_ release: UpdateLogic.Release) {
        found = release
        notice.version = updateNoticeVersion()
    }

    private func sayWaiting(_ version: String) {
        say("Roomsmith \(version) is available", "Close the open dialog; the update question appears right after.")
    }

    /// A message from outside the run loop (a task or a menu action).
    private func say(_ title: String, _ text: String, page: URL? = nil) {
        onRunLoop {
            if let notify = self.notify { notify(title, text) } else { self.tell(title, text, page: page) }
        }
    }

    private var hasSheet: Bool { NSApp?.windows.contains { $0.attachedSheet != nil } ?? false }

    /// Modal dialogs and quitting run from the run loop, not from inside a task, so the main queue keeps working.
    private func onRunLoop(_ body: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated(body) }
    }

    // MARK: Question

    private func blockReason() -> String? {
        let app = Bundle.main.bundleURL
        let files = FileManager.default
        let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        let writable = files.isWritableFile(atPath: app.path) && files.isWritableFile(atPath: app.deletingLastPathComponent().path)
        switch UpdateLogic.installBlock(path: app.path, writable: writable, readOnlyVolume: readOnly) {
        case nil: return nil
        case .translocated, .diskImage: return "Move Roomsmith to the Applications folder to install updates from here."
        case .buildFolder: return "This copy runs from a build folder and is not replaced."
        case .notWritable, .notAnApp: return "This copy cannot be replaced where it is."
        }
    }

    private func ask(_ release: UpdateLogic.Release, current: String, manual: Bool) {
        let blocked = blockReason() ?? (release.asset == nil ? "This release has no download that can be checked." : nil)
        let alert = NSAlert()
        alert.messageText = "Roomsmith \(release.version) is available"
        alert.informativeText = "You have version \(current)." + (blocked.map { " \($0)" } ?? "")
        alert.accessoryView = notesView(release.notes)
        let install = alert.addButton(withTitle: blocked == nil ? "Install and Relaunch" : "Open Release Page")
        install.toolTip = blocked == nil ? "Download the new version, check it, replace this app and open it again"
                                         : "Show the release on GitHub in the browser"
        // This question comes unasked at launch: a Return meant for something else must not start an install.
        if !manual { install.keyEquivalent = "" }
        let later = alert.addButton(withTitle: "Later")
        later.keyEquivalent = "\u{1b}"
        later.toolTip = "Ask again at the next launch"
        alert.addButton(withTitle: "Skip This Version").toolTip = "Do not ask again for version \(release.version)"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if blocked == nil, let asset = release.asset {
                self.install(release, asset: asset, current: current)
                return
            }
            NSWorkspace.shared.open(release.page)
            postponed = release.version
        case .alertThirdButtonReturn:
            AppDefaults.store.set(release.version, forKey: Self.skippedKey)
            notice.version = updateNoticeVersion()
        default:
            postponed = release.version
        }
        phase = .idle
    }

    private func notesView(_ notes: String) -> NSView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        scroll.borderType = .bezelBorder
        scroll.toolTip = "Release notes"
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.textContainerInset = NSSize(width: 4, height: 6)
            text.textStorage?.setAttributedString(ReleaseNotes.styled(notes))
        }
        return scroll
    }

    // MARK: Install

    private func install(_ release: UpdateLogic.Release, asset: UpdateLogic.Asset, current: String) {
        let app = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        phase = .downloading(release.version)
        lastError = nil
        downloadStatus = "Downloading Roomsmith \(release.version)…"
        statusModel = delegate?.workspace?.focused
        statusModel?.statusMessage = downloadStatus
        Task {
            do {
                let staged = try await SelfUpdateInstaller.stage(release, asset: asset, replacing: app,
                                                                 bundleID: bundleID, current: current)
                onRunLoop { self.quitAndSwap(staged, app: app, release: release) }
            } catch {
                onRunLoop { self.failed(error, page: release.page) }
            }
        }
    }

    /// Goes through the normal quit: unsaved projects are asked about, and only then are the apps swapped. Cancel there
    /// (or a failed swap) leaves the app running and unchanged.
    private func quitAndSwap(_ staged: SelfUpdateInstaller.Staged, app: URL, release: UpdateLogic.Release) {
        clearDownloadStatus()
        defer {
            // Only reached when the app did not quit.
            delegate?.beforeQuit = nil
            SelfUpdateInstaller.discard(staged, app: app)
            phase = .idle
        }
        guard let delegate, !hasSheet else {
            lastError = "A dialog was open in Roomsmith, so the update was not installed."
            phase = .idle
            tell("The update was not installed", "Close the open dialog, then choose Check for Updates again.")
            return
        }
        var failure: Error?
        var installedOnly = false
        delegate.beforeQuit = {
            do { try SelfUpdateInstaller.swap(app, with: staged) } catch { failure = error; return false }
            do { try SelfUpdateInstaller.relaunchAfterQuit(app) } catch { installedOnly = true; return false }
            SelfUpdateInstaller.discard(staged, app: app)
            return true
        }
        NSApp.terminate(nil)
        if let failure {
            failed(failure, page: release.page)
        } else if installedOnly {
            phase = .idle
            tell("Roomsmith \(release.version) is installed", "Quit and open the app again to use it.")
        } else {
            lastError = "Roomsmith was not quit (cancelled by the user), so the update was not installed."
            statusModel?.statusMessage = "Update cancelled"
        }
    }

    /// Takes the download note out of the status bar unless something else has replaced it meanwhile.
    private func clearDownloadStatus() {
        if let downloadStatus, statusModel?.statusMessage == downloadStatus { statusModel?.statusMessage = nil }
        downloadStatus = nil
    }

    private func failed(_ error: Error, page: URL) {
        phase = .idle
        clearDownloadStatus()
        let reason = (error as? SelfUpdateInstaller.Failure)?.text ?? error.localizedDescription
        var unchanged = " Your installed version was not changed."
        if case .notRestored = error as? SelfUpdateInstaller.Failure { unchanged = "" }
        lastError = reason + unchanged
        tell("The update could not be installed", reason + unchanged, page: page)
    }

    private func tell(_ title: String, _ text: String, page: URL? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK").toolTip = "Close this message"
        if page != nil { alert.addButton(withTitle: "Open Release Page").toolTip = "Show the release on GitHub in the browser" }
        if alert.runModal() == .alertSecondButtonReturn, let page { NSWorkspace.shared.open(page) }
    }

    // MARK: Agents

    func updateState() -> AgentUpdateState {
        let state: AgentUpdateState.Phase = switch phase {
        case .idle: .idle
        case .checking: .checking
        case .waiting: .waiting
        case .asking: .asking
        case .downloading: .downloading
        }
        return AgentUpdateState(current: current, latest: found, blocked: blockReason(), phase: state, lastError: lastError,
                                dialogOpen: hasSheet || NSApp?.modalWindow != nil)
    }

    /// Independent of the checks above: no dialog, no change of `phase` or of the time of the last check.
    func checkForUpdateByAgent() async throws -> AgentUpdateState {
        guard !disabled, let current else {
            throw AgentError(code: "UNSUPPORTED", message: disabled
                ? "Update checks are switched off in this run."
                : "This copy of Roomsmith has no version number, so it cannot check for updates.")
        }
        remember(try await fetch(current))
        return updateState()
    }

    func installUpdateByAgent(version: String) throws {
        guard !disabled, let current, let release = found, release.version == version,
              UpdateLogic.isNewer(version, than: current), let asset = release.asset,
              blockReason() == nil, phase == .idle else {
            throw AgentError(code: AgentError.conflict, message: "The update cannot be started now. Call app.check_update.")
        }
        install(release, asset: asset, current: current)
    }

    func updateNoticeVersion() -> String? {
        guard let current, let version = found?.version, UpdateLogic.isNewer(version, than: current),
              version != AppDefaults.store.string(forKey: Self.skippedKey) else { return nil }
        return version
    }

    func takeUpdateNotice(clientId: String) -> String? {
        guard let version = updateNoticeVersion(), noticed.insert("\(version) \(clientId)").inserted else { return nil }
        return version
    }
}

/// The newer version the status bar offers; nil while there is none or it was skipped.
@MainActor @Observable
final class UpdateNotice {
    var version: String?
}

/// "Check for Updates…" below "About Roomsmith".
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { SelfUpdate.shared.checkManually() }
                .help("Ask GitHub now whether a newer version of Roomsmith is available")
        }
    }
}
