import AppKit
import Testing
import RoomsmithCore
@testable import Roomsmith

private actor Calls {
    var count = 0
    func add() { count += 1 }
}

/// The replace step on small dummy apps in a temporary folder; no network, no windows, nothing outside that folder.
struct SelfUpdateInstallTests {
    private let files = FileManager.default
    private let bundleID = "test.roomsmith.dummy"

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func dummy(_ folder: URL, version: String, helper: Bool = false, identifier: String? = nil) throws -> URL {
        let app = folder.appendingPathComponent("Roomsmith.app", isDirectory: true)
        let binaries = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try files.createDirectory(at: binaries, withIntermediateDirectories: true)
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binaries.appendingPathComponent("Roomsmith"))
        let info = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version, "CFBundleExecutable": "Roomsmith",
                    "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if helper {  // as `scripts/bundle.sh` lays it out and signs it
            let nested = app.appendingPathComponent("Contents/Helpers/roomsmith-mcp")
            try files.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: nested)
            try run("/usr/bin/codesign", ["--force", "-s", "-", nested.path])
        }
        try run("/usr/bin/codesign", ["--force", "-s", "-"] + (identifier.map { ["-i", $0] } ?? []) + [app.path])
        return app
    }

    private func version(of app: URL) throws -> String? {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String
    }

    private func temporary() throws -> URL {
        let folder = files.temporaryDirectory.appendingPathComponent("self-update-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func verify(_ new: URL, against old: URL, version: String = "2.0.0") throws {
        try SelfUpdateInstaller.verify(new, bundleID: bundleID, version: version, current: "1.0.0", running: old)
    }

    @Test func zippedReleaseReplacesTheApp() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let built = try dummy(root.appendingPathComponent("built"), version: "2.0.0")
        let zip = root.appendingPathComponent("update.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", built.path, zip.path])
        let work = root.appendingPathComponent("work")
        try files.createDirectory(at: work, withIntermediateDirectories: true)

        #expect(throws: SelfUpdateInstaller.Failure.checksum) {
            try SelfUpdateInstaller.prepare(zip, sha256: String(repeating: "0", count: 64), in: work)
        }
        let new = try SelfUpdateInstaller.prepare(zip, sha256: SelfUpdateInstaller.sha256(of: zip), in: work)
        try verify(new, against: old)
        let staged = SelfUpdateInstaller.Staged(folder: work, app: new)
        try SelfUpdateInstaller.swap(old, with: staged)
        #expect(try version(of: old) == "2.0.0")
        SelfUpdateInstaller.discard(staged, app: old)
        #expect(!files.fileExists(atPath: work.path))
    }

    @Test func wrongOrAlteredDownloadsAreRefused() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let new = try dummy(root.appendingPathComponent("built"), version: "2.0.0")
        #expect(throws: SelfUpdateInstaller.Failure.rejected(.wrongVersion)) { try verify(new, against: old, version: "3.0.0") }
        try Data("changed".utf8).write(to: new.appendingPathComponent("Contents/extra"))
        #expect(throws: SelfUpdateInstaller.Failure.signature) { try verify(new, against: old) }
    }

    @Test func aFailedSwapLeavesTheOldApp() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let staged = SelfUpdateInstaller.Staged(folder: root, app: root.appendingPathComponent("missing.app"))
        #expect(throws: (any Error).self) { try SelfUpdateInstaller.swap(old, with: staged) }
        #expect(try version(of: old) == "1.0.0")
    }

    @Test func aTamperedHelperIsRefused() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let new = try dummy(root.appendingPathComponent("built"), version: "2.0.0", helper: true)
        try verify(new, against: old)
        let nested = new.appendingPathComponent("Contents/Helpers/roomsmith-mcp")
        try files.removeItem(at: nested)
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: nested)
        #expect(throws: SelfUpdateInstaller.Failure.signature) { try verify(new, against: old) }
    }

    @Test func aWrongSigningIdentifierIsRefused() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let new = try dummy(root.appendingPathComponent("built"), version: "2.0.0", identifier: "test.other.app")
        #expect(throws: SelfUpdateInstaller.Failure.signature) { try verify(new, against: old) }
    }

    @Test func aSymlinkedAppIsRefused() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let old = try dummy(root.appendingPathComponent("installed"), version: "1.0.0")
        let real = try dummy(root.appendingPathComponent("built"), version: "2.0.0")
        let unpacked = root.appendingPathComponent("new", isDirectory: true)
        try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let link = unpacked.appendingPathComponent("Roomsmith.app", isDirectory: true)  // the form `prepare` returns
        try files.createSymbolicLink(atPath: unpacked.path + "/Roomsmith.app", withDestinationPath: real.path)
        #expect(throws: SelfUpdateInstaller.Failure.rejected(.wrongApp)) { try verify(link, against: old) }
    }

    @Test func redirectsMustStayOnHTTPS() throws {
        let start = try #require(URL(string: "https://example.invalid/a"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: start)  // never resumed
        let response = try #require(HTTPURLResponse(url: start, statusCode: 302, httpVersion: nil, headerFields: nil))
        func follow(_ address: String) throws -> URLRequest? {
            var result: URLRequest?
            SelfUpdateInstaller.HTTPSOnly().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                       newRequest: URLRequest(url: try #require(URL(string: address)))) {
                result = $0
            }
            return result
        }
        #expect(try follow("http://example.invalid/b") == nil)
        #expect(try follow("file:///etc/hosts") == nil)
        let next = try #require(try follow("https://example.invalid/b"))
        #expect(next.value(forHTTPHeaderField: "Accept-Language") == "en")
        #expect(SelfUpdateInstaller.request(start, current: "1.0.0", timeout: 1)
            .value(forHTTPHeaderField: "Accept-Language") == "en")
    }

    /// A copy that looks like a bundled app (it has a version) must still stay offline in a test run.
    @Test @MainActor func testRunsNeverGoOnline() async throws {
        #expect(SelfUpdate.isDisabled)
        let calls = Calls()
        let update = SelfUpdate(version: "1.0.0", fetch: { _ in
            await calls.add()
            throw SelfUpdateInstaller.Failure.download
        }, notify: { title, _ in Issue.record("unexpected message: \(title)") })
        update.start(AppDelegate())
        update.checkManually()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await calls.count == 0)
    }

    /// A manual check always gets exactly one answer: up to date, failed, or asked for while another check is running.
    @Test @MainActor func aManualCheckAlwaysAnswersOnce() async throws {
        var titles: [String] = []
        func settle(_ count: Int) async throws {
            for _ in 0..<100 where titles.count < count { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let page = UpdateLogic.releasesPage
        let same = SelfUpdate(version: "1.0.0", disabled: false, fetch: { _ in
            try await Task.sleep(for: .milliseconds(100))
            return UpdateLogic.Release(version: "1.0.0", notes: "", page: page, asset: nil)
        }, notify: { title, _ in titles.append(title) })
        same.checkManually()
        try await Task.sleep(for: .milliseconds(30))
        same.checkManually()  // the running check answers for both
        try await settle(1)
        #expect(titles == ["Roomsmith is up to date"])
        same.checkManually()  // and the next one is not stuck
        try await settle(2)
        #expect(titles.count == 2)

        titles = []
        let offline = SelfUpdate(version: "1.0.0", disabled: false, fetch: { _ in throw SelfUpdateInstaller.Failure.download },
                                 notify: { title, _ in titles.append(title) })
        offline.checkManually()
        try await settle(1)
        offline.checkManually()
        try await settle(2)
        #expect(titles == ["Could not check for updates", "Could not check for updates"])
    }

    /// The check for agents remembers the release and never shows anything.
    @Test @MainActor func anAgentCheckFindsAReleaseWithoutADialog() async throws {
        func update(_ version: String) -> SelfUpdate {
            SelfUpdate(version: "1.0.0", disabled: false, fetch: { _ in
                UpdateLogic.Release(version: version, notes: "notes", page: UpdateLogic.releasesPage, asset: nil)
            }, notify: { title, _ in Issue.record("unexpected message: \(title)") })
        }
        let newer = update("9.8.7")
        #expect(newer.updateState().latest == nil)
        #expect(newer.updateNoticeVersion() == nil)
        let state = try await newer.checkForUpdateByAgent()
        #expect(state.latest?.version == "9.8.7")
        #expect(state.current == "1.0.0")
        #expect(state.phase == .idle)
        #expect(state.lastError == nil)
        #expect(newer.notice.version == "9.8.7")
        #expect(newer.takeUpdateNotice(clientId: "a") == "9.8.7")
        #expect(newer.takeUpdateNotice(clientId: "a") == nil)
        #expect(newer.takeUpdateNotice(clientId: "b") == "9.8.7")
        #expect(newer.updateNoticeVersion() == "9.8.7")
        // No asset and not the found version: nothing is started.
        #expect(throws: AgentError.self) { try newer.installUpdateByAgent(version: "9.8.7") }
        #expect(throws: AgentError.self) { try newer.installUpdateByAgent(version: "9.9.9") }
        #expect(newer.updateState().phase == .idle)

        let same = update("1.0.0")
        #expect(try await same.checkForUpdateByAgent().latest?.version == "1.0.0")
        #expect(same.updateNoticeVersion() == nil)
        #expect(same.notice.version == nil)
    }

    @Test @MainActor func anAgentCheckReportsFailures() async throws {
        let offline = SelfUpdate(version: "1.0.0", disabled: false, fetch: { _ in throw SelfUpdateInstaller.Failure.download },
                                 notify: { title, _ in Issue.record("unexpected message: \(title)") })
        await #expect(throws: SelfUpdateInstaller.Failure.self) { _ = try await offline.checkForUpdateByAgent() }
        for (version, disabled) in [(String?.none, false), ("1.0.0", true)] {
            let dev = SelfUpdate(version: version, disabled: disabled, fetch: { _ in
                Issue.record("must stay offline")
                throw SelfUpdateInstaller.Failure.download
            })
            do {
                _ = try await dev.checkForUpdateByAgent()
                Issue.record("expected UNSUPPORTED")
            } catch let error as AgentError {
                #expect(error.code == "UNSUPPORTED")
            }
        }
    }

    @Test @MainActor func releaseNotesAreReadable() {
        let notes = "## What's new\r\n\r\n- **Bold** and `code`\r\n  * [page](https://example.invalid/a) [file](file:///etc/hosts)"
        let text = ReleaseNotes.styled(notes)
        #expect(text.string == "What's new\n\n• Bold and code\n  • page file")
        func attributes(at part: String) -> [NSAttributedString.Key: Any] {
            text.attributes(at: (text.string as NSString).range(of: part).location, effectiveRange: nil)
        }
        func isBold(_ part: String) -> Bool {
            (attributes(at: part)[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true
        }
        #expect(isBold("What") && isBold("Bold"))
        #expect(!isBold("and"))
        #expect((attributes(at: "code")[.font] as? NSFont)?.isFixedPitch == true)
        #expect((attributes(at: "page")[.link] as? URL)?.absoluteString == "https://example.invalid/a")
        #expect(attributes(at: "file")[.link] == nil)
        #expect(ReleaseNotes.styled(" \n").string == "No release notes.")
    }
}
