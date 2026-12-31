import Foundation
import Testing
@testable import RoomsmithCore

// MARK: - Test doubles

@MainActor
private final class FakeUpdater: AgentUpdateBridge {
    var state = AgentUpdateState(current: "1.0.0", latest: nil)
    var found: UpdateLogic.Release?
    var failure: Error?
    var installed: [String] = []
    var skipped = false
    private var told: Set<String> = []

    func updateState() -> AgentUpdateState { state }
    func checkForUpdateByAgent() async throws -> AgentUpdateState {
        if let failure { throw failure }
        state.latest = found
        return state
    }
    func installUpdateByAgent(version: String) throws { installed.append(version) }
    func updateNoticeVersion() -> String? {
        guard !skipped, let current = state.current, let v = state.latest?.version,
              UpdateLogic.isNewer(v, than: current) else { return nil }
        return v
    }
    func takeUpdateNotice(clientId: String) -> String? {
        guard let v = updateNoticeVersion(), told.insert(clientId).inserted else { return nil }
        return v
    }
}

@MainActor
private final class UpdateContext: AgentAppContext {
    var selection: Set<UUID> = []
    var activeLevelId: UUID
    var fileURL: URL?
    var appVersion = "1.0.0"
    var updater: FakeUpdater?
    var tabs: FakeTabs?
    var updateBridge: AgentUpdateBridge? { updater }
    var workspaceBridge: AgentWorkspaceBridge? { tabs }
    var viewBridge: AgentViewBridge? { nil }
    init(activeLevelId: UUID) { self.activeLevelId = activeLevelId }
    func saveForAgent() throws -> String { "" }
}

@MainActor
private final class FakeTabs: AgentWorkspaceBridge {
    var tabs: [AgentWorkspaceTab] = []
    func workspaceTabs() -> [AgentWorkspaceTab] { tabs }
    func workspaceActivate(_ id: UUID) throws {}
    func workspaceOpen(_ url: URL?) throws -> UUID { UUID() }
    func workspaceClose(_ id: UUID, discard: Bool) throws {}
    func workspaceProject(_ id: UUID) -> Project? { nil }
    func workspaceShowCompare(left: UUID, right: UUID, arrangement: AgentArrangement?) throws {}
    func workspaceTransfer(ids: [UUID], from source: DocumentStore, to target: UUID, move: Bool,
                           clientId: String) throws -> AgentTransferOutcome {
        AgentTransferOutcome(targetName: "", newIds: [], moved: move, deleteError: nil)
    }
}

private func release(_ version: String = "2.0.0", asset: Bool = true) -> UpdateLogic.Release {
    UpdateLogic.Release(version: version, notes: "# New\n- thing", page: UpdateLogic.releasesPage,
                        asset: asset ? UpdateLogic.Asset(url: UpdateLogic.releasesPage, sha256: String(repeating: "a", count: 64)) : nil)
}

@MainActor
private struct Rig {
    let store = DocumentStore(project: Project.empty(name: "Flat"))
    let context: UpdateContext
    let updater = FakeUpdater()
    let registry: ToolRegistry

    init(bridge: Bool = true, write: Bool = true) {
        store.agentWriteEnabled = write
        context = UpdateContext(activeLevelId: store.project.levels[0].id)
        context.updater = bridge ? updater : nil
        registry = ToolRegistry(store: store, context: context)
    }

    func call(_ tool: String, _ args: JSONValue = .object([:]), client: String = "a") async -> AgentResponse {
        await registry.call(AgentRequest(id: 1, token: "t", clientId: client, tool: tool, arguments: args))
    }

    /// A rig whose last check already found `found`.
    static func knowing(_ found: UpdateLogic.Release = release()) -> Rig {
        let rig = Rig()
        rig.updater.state.latest = found
        return rig
    }

    func install(_ version: String = "2.0.0") async -> AgentResponse {
        await call("app.install_update", ["version": .string(version)])
    }
}

// MARK: - Tests

@MainActor
struct UpdateToolTests {
    @Test func checkReportsTheNewRelease() async {
        let rig = Rig()
        rig.updater.found = release()
        let r = await rig.call("app.check_update")
        #expect(r.ok)
        #expect(r.result?["appVersion"]?.stringValue == "1.0.0")
        #expect(r.result?["latestVersion"]?.stringValue == "2.0.0")
        #expect(r.result?["updateAvailable"] == .bool(true))
        #expect(r.result?["canInstall"] == .bool(true))
        #expect(r.result?["changelog"]?.stringValue == "# New\n- thing")
        #expect(r.result?["releasePage"]?.stringValue == UpdateLogic.releasesPage.absoluteString)
        #expect(r.result?["blockedReason"] == .null)
        #expect(r.result?["lastError"] == .null)
        #expect(r.result?["state"]?.stringValue == "idle")
    }

    @Test func checkReportsUpToDateBlockedAndFailure() async {
        let rig = Rig()
        rig.updater.found = release("1.0.0")
        var r = await rig.call("app.check_update")
        #expect(r.result?["updateAvailable"] == .bool(false))
        #expect(r.result?["canInstall"] == .bool(false))

        rig.updater.found = release(asset: false)
        rig.updater.state.lastError = "boom"
        r = await rig.call("app.check_update")
        #expect(r.result?["canInstall"] == .bool(false))
        #expect(r.result?["blockedReason"]?.stringValue?.contains("no download") == true)
        #expect(r.result?["lastError"]?.stringValue == "boom")

        rig.updater.failure = URLError(.notConnectedToInternet)
        r = await rig.call("app.check_update")
        #expect(r.error?.code == AgentError.internal)
        #expect(r.error?.message.contains("Could not check for updates") == true)
    }

    @Test func bothToolsNeedAnUpdater() async {
        let rig = Rig(bridge: false)
        #expect(await rig.call("app.check_update").error?.code == "UNSUPPORTED")
        #expect(await rig.install().error?.code == "UNSUPPORTED")
    }

    @Test func installRefusals() async {
        let locked = Rig(write: false)
        locked.updater.state.latest = release()
        #expect(await locked.install().error?.code == AgentError.writeLocked)
        #expect(locked.updater.installed.isEmpty)

        let unchecked = Rig()
        var r = await unchecked.install()
        #expect(r.error?.code == AgentError.invalidArgument)
        #expect(r.error?.message.contains("app.check_update") == true)
        #expect(await unchecked.call("app.install_update").error?.code == AgentError.invalidArgument)

        #expect(await Rig.knowing().install("3.0.0").error?.code == AgentError.invalidArgument)
        #expect(await Rig.knowing(release("1.0.0")).install("1.0.0").error?.code == AgentError.invalidArgument)

        let blocked = Rig.knowing()
        blocked.updater.state.blocked = "This copy runs from a build folder and is not replaced."
        r = await blocked.install()
        #expect(r.error?.code == "UNSUPPORTED")
        #expect(r.error?.message.contains("build folder") == true)
        #expect(r.error?.message.contains(UpdateLogic.releasesPage.absoluteString) == true)
        #expect(await Rig.knowing(release(asset: false)).install().error?.code == "UNSUPPORTED")

        for phase in [AgentUpdateState.Phase.checking, .waiting, .asking, .downloading] {
            let busy = Rig.knowing()
            busy.updater.state.phase = phase
            r = await busy.install()
            #expect(r.error?.code == AgentError.busy, "\(phase)")
            #expect(busy.updater.installed.isEmpty)
        }

        // An open sheet (for example the Agents panel) would stop the restart after the whole download.
        let dialog = Rig.knowing()
        dialog.updater.state.dialogOpen = true
        r = await dialog.install()
        #expect(r.error?.code == AgentError.busy)
        #expect(r.error?.message.contains("dialog") == true)
        #expect(dialog.updater.installed.isEmpty)
        dialog.updater.state.dialogOpen = false
        #expect(await dialog.install().error == nil)
    }

    @Test func installRefusesUnsavedProjects() async {
        let single = Rig.knowing()
        _ = await single.call("project.update_settings", ["snapEnabled": false])
        #expect(single.store.isDirty)
        var r = await single.install()
        #expect(r.error?.code == AgentError.conflict)
        #expect(r.error?.message.contains("'Flat'") == true)

        // Another tab than the active one counts too.
        let rig = Rig.knowing()
        let tabs = FakeTabs()
        tabs.tabs = [AgentWorkspaceTab(id: UUID(), projectId: UUID(), name: "Flat", path: nil, dirty: false, active: true, inCompare: false),
                     AgentWorkspaceTab(id: UUID(), projectId: UUID(), name: "Loft", path: nil, dirty: true, active: false, inCompare: false)]
        rig.context.tabs = tabs
        r = await rig.install()
        #expect(r.error?.code == AgentError.conflict)
        #expect(r.error?.message.contains("'Loft'") == true)
        #expect(r.error?.message.contains("'Flat'") == false)
        #expect(rig.updater.installed.isEmpty)
    }

    @Test func installStartsOnce() async {
        let rig = Rig.knowing()
        let r = await rig.install()
        #expect(r.ok, "\(r.error?.message ?? "")")
        #expect(r.result?["started"] == .bool(true))
        #expect(r.result?["version"]?.stringValue == "2.0.0")
        #expect(r.result?["changelog"]?.stringValue == "# New\n- thing")
        #expect(r.result?["note"]?.stringValue?.isEmpty == false)
        #expect(r.result?["updateAvailable"] == nil)
        #expect(rig.updater.installed == ["2.0.0"])
    }

    @Test func neitherToolRunsInABatch() async {
        let rig = Rig.knowing()
        for tool in ["app.check_update", "app.install_update"] {
            let r = await rig.call("app.batch", ["steps": [["tool": .string(tool), "arguments": ["version": "2.0.0"]]]])
            #expect(r.error?.code == AgentError.invalidArgument)
        }
        #expect(rig.updater.installed.isEmpty)
    }

    @Test func otherResultsNameTheUpdateOncePerClient() async {
        let rig = Rig.knowing()
        var r = await rig.call("scene.list_objects")
        #expect(r.result?["updateAvailable"]?["version"]?.stringValue == "2.0.0")
        #expect(r.result?["updateAvailable"]?["hint"]?.stringValue?.contains("app.install_update") == true)
        r = await rig.call("scene.list_objects")
        #expect(r.result?["updateAvailable"] == nil)
        r = await rig.call("scene.list_objects", client: "b")
        #expect(r.result?["updateAvailable"] != nil)
    }

    @Test func overviewToolsAlwaysNameTheUpdate() async {
        let tools = ["app.get_capabilities", "app.get_active_project", "project.get_summary"]
        let rig = Rig.knowing()
        for tool in tools + tools {
            let r = await rig.call(tool)
            #expect(r.result?["updateAvailable"]?["version"]?.stringValue == "2.0.0", "\(tool)")
        }
        // Told there, so not again elsewhere.
        let r = await rig.call("scene.list_objects")
        #expect(r.result?["updateAvailable"] == nil)
    }

    @Test func nothingIsAddedWithoutANewerVersionOrWhenSkipped() async {
        let skipped = Rig.knowing()
        skipped.updater.skipped = true
        for rig in [Rig(), Rig(bridge: false), skipped, Rig.knowing(release("1.0.0"))] {
            for tool in ["app.get_capabilities", "scene.list_objects"] {
                let r = await rig.call(tool)
                #expect(r.ok && r.result?["updateAvailable"] == nil)
            }
        }
    }

    @Test func imageResultsStayUntouched() {
        let updater = FakeUpdater()
        updater.state.latest = release()
        let picture: JSONValue = ["image": ["mimeType": "image/png", "base64": ""]]
        #expect(UpdateTools.addNotice(to: picture, tool: "render.plan_image", clientId: "a", bridge: updater) == picture)
        // The notice was not used up by it.
        #expect(updater.takeUpdateNotice(clientId: "a") == "2.0.0")
    }
}
