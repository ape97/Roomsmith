import Foundation
import Testing
@testable import RoomsmithCore

struct SelfUpdateLogicTests {
    private let sum = String(repeating: "ab", count: 32)
    private let zip = "https://github.com/ape97/Roomsmith/releases/download/v1.10.0/Roomsmith-1.10.0.zip"

    private func json(tag: String = "v1.10.0", url: String? = nil, digest: String? = nil, extra: String = "") -> Data {
        let url = url ?? zip
        let digest = digest ?? "sha256:\(sum)"
        return Data("""
        {"tag_name":"\(tag)","html_url":"https://github.com/ape97/Roomsmith/releases/tag/\(tag)","body":"Notes",\(extra)
         "assets":[{"name":"Roomsmith-1.10.0.zip.sha256"},
                   {"name":"Roomsmith-1.10.0.zip","browser_download_url":"\(url)","digest":"\(digest)"}]}
        """.utf8)
    }

    @Test func releaseIsParsed() throws {
        let release = try #require(UpdateLogic.parse(json()))
        #expect(release.version == "1.10.0")
        #expect(release.notes == "Notes")
        #expect(release.asset == UpdateLogic.Asset(url: URL(string: zip)!, sha256: sum))
    }

    @Test func foreignOrUncheckableAssetsAreRefused() {
        #expect(UpdateLogic.parse(json(url: "https://example.com/Roomsmith-1.10.0.zip"))?.asset == nil)
        #expect(UpdateLogic.parse(json(url: zip.replacingOccurrences(of: "https", with: "http")))?.asset == nil)
        #expect(UpdateLogic.parse(json(url: zip.replacingOccurrences(of: "ape97", with: "other")))?.asset == nil)
        #expect(UpdateLogic.parse(json(digest: "sha256:12"))?.asset == nil)
        #expect(UpdateLogic.parse(json(digest: ""))?.asset == nil)
    }

    @Test func draftsPrereleasesAndOddTagsAreIgnored() {
        #expect(UpdateLogic.parse(json(extra: "\"draft\":true,")) == nil)
        #expect(UpdateLogic.parse(json(extra: "\"prerelease\":true,")) == nil)
        for tag in ["latest", "v1.2.0-beta", "v1..2", "v"] { #expect(UpdateLogic.parse(json(tag: tag)) == nil) }
        #expect(UpdateLogic.parse(Data("{}".utf8)) == nil)
    }

    @Test func versionsCompareNumerically() {
        #expect(UpdateLogic.isNewer("1.10.0", than: "1.9.3"))
        #expect(UpdateLogic.isNewer("2.0", than: "1.99.99"))
        #expect(!UpdateLogic.isNewer("1.3", than: "1.3.0"))
        #expect(!UpdateLogic.isNewer("1.1.1", than: "1.2.0"))
        #expect(!UpdateLogic.isNewer("junk", than: "1.0.0"))
    }

    @Test func skipAndLaterSilenceOnlyAutomaticChecks() {
        func decide(_ latest: String, skipped: String? = nil, postponed: String? = nil, manual: Bool = false) -> UpdateLogic.Decision {
            UpdateLogic.decide(latest: latest, current: "1.2.0", skipped: skipped, postponed: postponed, manual: manual)
        }
        #expect(decide("1.3.0") == .offer)
        #expect(decide("1.2.0") == .upToDate)
        #expect(decide("1.1.0", manual: true) == .upToDate)
        #expect(decide("1.3.0", skipped: "1.3.0") == .quiet)
        #expect(decide("1.3.0", postponed: "1.3.0") == .quiet)
        #expect(decide("1.3.1", skipped: "1.3.0") == .offer)
        #expect(decide("1.3.0", skipped: "1.3.0", manual: true) == .offer)
    }

    @Test func dailyInterval() {
        let now = Date()
        #expect(UpdateLogic.isDue(lastCheck: nil, now: now))
        #expect(!UpdateLogic.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateLogic.isDue(lastCheck: now.addingTimeInterval(-UpdateLogic.interval), now: now))
        #expect(UpdateLogic.isDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    @Test func aFailedCheckIsRetriedSoon() {
        let now = Date()
        func due(failedAgo: TimeInterval?) -> Bool {
            UpdateLogic.isDue(lastCheck: now.addingTimeInterval(-3600),
                              lastFailure: failedAgo.map { now.addingTimeInterval(-$0) }, now: now)
        }
        #expect(!due(failedAgo: nil))
        #expect(!due(failedAgo: 60))
        #expect(due(failedAgo: UpdateLogic.retryDelay))
        #expect(due(failedAgo: -3600))  // clock set back
        #expect(!UpdateLogic.isDue(lastCheck: nil, lastFailure: now, now: now))  // no tight loop
    }

    @Test func copiesThatMustNotBeReplaced() {
        func block(_ path: String, writable: Bool = true, readOnly: Bool = false) -> UpdateLogic.Block? {
            UpdateLogic.installBlock(path: path, writable: writable, readOnlyVolume: readOnly)
        }
        #expect(block("/Applications/Roomsmith.app") == nil)
        #expect(block("/Applications/Roomsmith.app", writable: false) == .notWritable)
        #expect(block("/Volumes/Roomsmith/Roomsmith.app") == .diskImage)
        #expect(block("/mnt/x/Roomsmith.app", readOnly: true) == .diskImage)
        #expect(block("/private/var/folders/a/AppTranslocation/b/d/Roomsmith.app") == .translocated)
        #expect(block("/src/Roomsmith/build/Roomsmith.app") == .buildFolder)
        #expect(block("/src/.build-x/debug/Roomsmith.app") == .buildFolder)
        #expect(block("/src/debug/Roomsmith") == .notAnApp)
    }

    @Test func unpackedAppMustBeThePromisedOne() {
        func check(id: String = "a.b", short: String = "1.3.0", minimum: String = "26.0", version: String = "1.3.0",
                   current: String = "1.2.0") -> UpdateLogic.Rejection? {
            UpdateLogic.check(info: ["CFBundleIdentifier": id, "CFBundleShortVersionString": short, "LSMinimumSystemVersion": minimum],
                              bundleID: "a.b", version: version, current: current, system: "26.1.0")
        }
        #expect(check() == nil)
        #expect(check(id: "a.c") == .wrongApp)
        #expect(check(short: "1.4.0") == .wrongVersion)
        #expect(check(current: "1.3.0") == .notNewer)
        #expect(check(minimum: "27.0") == .needsNewerSystem)
    }
}
