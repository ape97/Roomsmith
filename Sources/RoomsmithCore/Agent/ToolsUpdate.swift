import Foundation

// MARK: - App bridge

/// What `app.check_update` and `app.install_update` know about the self-updater.
public struct AgentUpdateState: Sendable, Equatable {
    public enum Phase: String, Sendable { case idle, checking, waiting, asking, downloading }
    /// Version of this copy; nil for a development copy without one.
    public var current: String?
    /// The newest release the last check found; nil before the first successful check.
    public var latest: UpdateLogic.Release?
    /// Plain reason why this copy cannot be replaced, or nil.
    public var blocked: String?
    public var phase: Phase
    /// Why the last install did not happen.
    public var lastError: String?
    /// A sheet or message is open; the app cannot quit for the update until it is closed.
    public var dialogOpen: Bool
    public init(current: String?, latest: UpdateLogic.Release?, blocked: String? = nil, phase: Phase = .idle,
                lastError: String? = nil, dialogOpen: Bool = false) {
        self.current = current; self.latest = latest; self.blocked = blocked; self.phase = phase; self.lastError = lastError
        self.dialogOpen = dialogOpen
    }
}

/// The self-updater of the running app. Implemented by the app; the tools live in the core and are tested against a fake.
@MainActor
public protocol AgentUpdateBridge: AnyObject {
    func updateState() -> AgentUpdateState
    /// Asks GitHub now and remembers the release. Shows no dialog. Throws when it cannot be reached.
    func checkForUpdateByAgent() async throws -> AgentUpdateState
    /// Starts the download and install of `version`, the same way as the button in the update question.
    func installUpdateByAgent(version: String) throws
    /// The newer version known from the last check, unless the user chose "Skip This Version" for it.
    func updateNoticeVersion() -> String?
    /// Like `updateNoticeVersion`, but only once per client, version and app run.
    func takeUpdateNotice(clientId: String) -> String?
}

extension AgentAppContext {
    public var updateBridge: AgentUpdateBridge? { nil }
}

// MARK: - app.check_update and app.install_update

@MainActor
enum UpdateTools {
    static let checkName = "app.check_update"
    static let installName = "app.install_update"
    /// Their results always name a known update; the others do so once per client.
    static let alwaysNotify: Set<String> = ["app.get_capabilities", "app.get_active_project", "project.get_summary"]

    /// Adds `updateAvailable` to a successful result, so that an agent learns about a newer version without asking.
    static func addNotice(to result: JSONValue, tool: String, clientId: String, bridge: AgentUpdateBridge?) -> JSONValue {
        guard let bridge, tool != checkName, tool != installName,
              case .object(var o) = result, o["image"] == nil else { return result }
        let version: String?
        if alwaysNotify.contains(tool) {
            version = bridge.updateNoticeVersion()
            if version != nil { _ = bridge.takeUpdateNotice(clientId: clientId) }
        } else {
            version = bridge.takeUpdateNotice(clientId: clientId)
        }
        guard let version else { return result }
        o["updateAvailable"] = .object(["version": .string(version), "hint": .string(
            "Tell the user once that Roomsmith \(version) is available, show the changelog with \(checkName), "
                + "and install with \(installName) only if they agree.")])
        return .object(o)
    }

    private static func bridge(_ env: ToolEnv) throws -> AgentUpdateBridge {
        guard let b = env.context.updateBridge else {
            throw AgentError.unsupportedFeature("Updates need the installed Roomsmith app; this app context has no updater.")
        }
        return b
    }

    private static func isNewer(_ state: AgentUpdateState) -> Bool {
        guard let current = state.current, let latest = state.latest else { return false }
        return UpdateLogic.isNewer(latest.version, than: current)
    }

    /// Why the found release cannot be installed here, or nil.
    private static func blockedReason(_ state: AgentUpdateState) -> String? {
        if let blocked = state.blocked { return blocked }
        if let latest = state.latest, latest.asset == nil { return "This release has no download that can be checked." }
        return nil
    }

    private static func busyMessage(_ phase: AgentUpdateState.Phase) -> String? {
        switch phase {
        case .idle: nil
        case .checking: "Roomsmith is checking for updates right now. Try again in a few seconds."
        case .waiting: "The update question opens in Roomsmith as soon as the open dialog is closed. Ask the user to answer it there."
        case .asking: "The update question with the changelog is on the user's screen. Ask them to answer it there."
        case .downloading: "The update is already being downloaded. Wait until Roomsmith has restarted."
        }
    }

    static func specs() -> [ToolSpec] {
        [
            .asyncRead(checkName,
                       "Asks GitHub now whether a newer version of Roomsmith exists. Returns the versions, the changelog, the release page, whether this copy can install it, and why the last install failed. Changes nothing.") { env, _ in
                let bridge = try bridge(env)
                let state: AgentUpdateState
                do { state = try await bridge.checkForUpdateByAgent() } catch let error as AgentError { throw error } catch {
                    throw AgentError(code: AgentError.internal,
                                     message: "Could not check for updates: GitHub could not be reached or gave an unusable answer. Try again later.")
                }
                let newer = isNewer(state), blocked = blockedReason(state)
                return .object([
                    "appVersion": .string(state.current ?? env.context.appVersion),
                    "latestVersion": state.latest.map { .string($0.version) } ?? .null,
                    "updateAvailable": .bool(newer),
                    "changelog": .string(state.latest?.notes ?? ""),
                    "releasePage": .string((state.latest?.page ?? UpdateLogic.releasesPage).absoluteString),
                    "canInstall": .bool(newer && blocked == nil),
                    "blockedReason": blocked.map { .string($0) } ?? .null,
                    "state": .string(state.phase.rawValue),
                    "lastError": state.lastError.map { .string($0) } ?? .null,
                ])
            },
            .action(installName,
                    "Downloads, checks and installs the newer version, then quits and reopens Roomsmith. Call it only when the user asked for or agreed to the update, and show them the changelog (app.check_update) first. All open projects must be saved. The app reopens with the same projects; calls fail with NOT_RUNNING for some seconds, then verify `appVersion` with app.get_capabilities. Needs write access.",
                    ["version": S.str("Version to install: `latestVersion` of app.check_update.")],
                    required: ["version"]) { env, a in
                let bridge = try bridge(env)
                try env.requireWriteAccess("\(installName) replaces the app")
                let version = try a.string("version") ?? ""
                let state = bridge.updateState()
                guard let latest = state.latest, latest.version == version, isNewer(state) else {
                    throw ToolError.invalid("version", "is not the newer version found by the last check. Call \(checkName) and pass its latestVersion")
                }
                if let blocked = blockedReason(state) {
                    throw AgentError.unsupportedFeature("\(blocked) Release page: \(latest.page.absoluteString)")
                }
                if let message = busyMessage(state.phase) { throw AgentError(code: AgentError.busy, message: message) }
                if state.dialogOpen {
                    throw AgentError(code: AgentError.busy, message: "A dialog is open in Roomsmith, so it cannot restart. Ask the user to close it, then try again.")
                }
                let unsaved = env.context.workspaceBridge.map { $0.workspaceTabs().filter(\.dirty).map(\.name) }
                    ?? (env.store.isDirty ? [env.project.name] : [])
                guard unsaved.isEmpty else {
                    throw AgentError(code: AgentError.conflict,
                                     message: "Unsaved changes in \(unsaved.map { "'\($0)'" }.joined(separator: ", ")). Save these projects first (project.save, or project.save_as for a new one), then try again.",
                                     details: .object(["projects": .array(unsaved.map { .string($0) })]))
                }
                try bridge.installUpdateByAgent(version: version)
                return .object([
                    "started": true,
                    "version": .string(version),
                    "changelog": .string(latest.notes),
                    "note": .string("Roomsmith downloads and checks the update, then quits and reopens. Calls fail with NOT_RUNNING for some seconds; then verify appVersion with app.get_capabilities. If it did not change, \(checkName) reports the reason in lastError."),
                ])
            },
        ]
    }
}
