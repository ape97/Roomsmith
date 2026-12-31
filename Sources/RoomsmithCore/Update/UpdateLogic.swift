import Foundation

/// The decisions of the self-updater without network or UI: release JSON, versions, which file to download, whether to
/// ask, whether this copy of the app may be replaced and whether an unpacked download is the promised app.
public enum UpdateLogic {
    public static let repository = "ape97/Roomsmith"
    public static let appName = "Roomsmith"
    public static let apiURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    public static let interval: TimeInterval = 24 * 60 * 60
    public static let retryDelay: TimeInterval = 15 * 60

    public struct Asset: Equatable, Sendable {
        public let url: URL
        public let sha256: String
        public init(url: URL, sha256: String) { self.url = url; self.sha256 = sha256 }
    }

    public struct Release: Equatable, Sendable {
        public let version: String
        public let notes: String
        public let page: URL
        /// Nil when the release has no zip that can be checked: it can only be offered as a page to open.
        public let asset: Asset?
        public init(version: String, notes: String, page: URL, asset: Asset?) {
            self.version = version; self.notes = notes; self.page = page; self.asset = asset
        }
    }

    /// "v1.3.0" or "1.3.0" gives "1.3.0"; anything that is not plain dotted numbers gives nil.
    public static func version(fromTag tag: String) -> String? {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return components(text) == nil ? nil : text
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
        return numbers.count == parts.count ? numbers : nil
    }

    /// Numeric comparison per component: 1.10.0 is newer than 1.9.3, 1.3 equals 1.3.0. False for unreadable versions.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = components(a), let y = components(b) else { return false }
        for i in 0 ..< max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Reads GitHub's release JSON. Drafts, prereleases and odd tags give nil; page and zip must belong to this repository.
    public static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String, let version = version(fromTag: tag) else { return nil }
        let prefix = "https://github.com/\(repository)/releases/"
        let page = (json["html_url"] as? String).flatMap { $0.hasPrefix(prefix) ? URL(string: $0) : nil } ?? releasesPage
        return Release(version: version, notes: json["body"] as? String ?? "", page: page,
                       asset: asset(in: json, tag: tag, version: version))
    }

    /// `Roomsmith-<version>.zip` of this release, only at its expected address and only with GitHub's SHA-256.
    static func asset(in json: [String: Any], tag: String, version: String) -> Asset? {
        let name = "\(appName)-\(version).zip"
        let address = "https://github.com/\(repository)/releases/download/\(tag)/\(name)"
        guard let item = (json["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == name }),
              item["browser_download_url"] as? String == address, let url = URL(string: address),
              let digest = item["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let sum = digest.dropFirst("sha256:".count).lowercased()
        guard sum.count == 64, sum.allSatisfy(\.isHexDigit) else { return nil }
        return Asset(url: url, sha256: sum)
    }

    public enum Decision: Equatable, Sendable { case offer, upToDate, quiet }

    /// `skipped`: never ask again for that version. `postponed`: "Later" was chosen in this run. A manual check ignores
    /// both.
    public static func decide(latest: String, current: String, skipped: String?, postponed: String?, manual: Bool) -> Decision {
        guard isNewer(latest, than: current) else { return .upToDate }
        if !manual, latest == skipped || latest == postponed { return .quiet }
        return .offer
    }

    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now  // clock set back: check again
    }

    /// After a failed check the next try comes after `retryDelay` instead of waiting for the daily one.
    public static func isDue(lastCheck: Date?, lastFailure: Date?, now: Date) -> Bool {
        guard let lastFailure else { return isDue(lastCheck: lastCheck, now: now) }
        return now.timeIntervalSince(lastFailure) >= retryDelay || lastFailure > now
    }

    public enum Block: Equatable, Sendable { case notAnApp, translocated, diskImage, buildFolder, notWritable }

    /// Why the app at `path` must not be replaced, or nil.
    public static func installBlock(path: String, writable: Bool, readOnlyVolume: Bool) -> Block? {
        let parts = URL(fileURLWithPath: path).pathComponents
        if !path.hasSuffix(".app") { return .notAnApp }
        if parts.contains("AppTranslocation") { return .translocated }
        if readOnlyVolume || (parts.count > 1 && parts[1] == "Volumes") { return .diskImage }
        if parts.contains(where: { $0 == "build" || $0 == "DerivedData" || $0.hasPrefix(".build") }) { return .buildFolder }
        return writable ? nil : .notWritable
    }

    public enum Rejection: Error, Equatable, Sendable { case wrongApp, wrongVersion, notNewer, needsNewerSystem }

    /// Whether the unpacked app's Info.plist describes the promised version of this app, able to run here.
    public static func check(info: [String: Any], bundleID: String, version: String, current: String,
                             system: String) -> Rejection? {
        guard !bundleID.isEmpty, info["CFBundleIdentifier"] as? String == bundleID else { return .wrongApp }
        guard info["CFBundleShortVersionString"] as? String == version else { return .wrongVersion }
        guard isNewer(version, than: current) else { return .notNewer }
        if let minimum = info["LSMinimumSystemVersion"] as? String, isNewer(minimum, than: system) { return .needsNewerSystem }
        return nil
    }
}
