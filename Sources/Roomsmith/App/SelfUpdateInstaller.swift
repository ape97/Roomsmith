import CryptoKit
import Foundation
import RoomsmithCore
import Security

/// The file work of an update: download the release zip, compare its SHA-256, unpack into a fresh own folder, check the
/// app inside and swap the two bundles. Nothing here shows UI.
enum SelfUpdateInstaller {
    enum Failure: Error, Equatable {
        case download, checksum, unpack, rejected(UpdateLogic.Rejection), signature, notRestored(String)

        var text: String {
            switch self {
            case .download: return "The download failed."
            case .checksum: return "The download is damaged (its checksum does not match)."
            case .unpack: return "The download could not be unpacked."
            case .rejected(.needsNewerSystem): return "The new version needs a newer macOS."
            case .rejected: return "The download is not the announced version of Roomsmith."
            case .signature: return "The code signature of the download is not valid."
            case .notRestored(let path): return "The previous app is now at \(path). Move it back by hand."
            }
        }
    }

    /// A verified new app, waiting in its own temporary folder for the swap.
    struct Staged: Sendable {
        let folder: URL
        let app: URL
    }

    /// Downloads and checks; the installed app is not touched. The folder is on the app's volume, so the swap is a rename.
    static func stage(_ release: UpdateLogic.Release, asset: UpdateLogic.Asset, replacing app: URL,
                      bundleID: String, current: String) async throws -> Staged {
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let zip = folder.appendingPathComponent("update.zip")
            try await download(asset.url, to: zip, current: current)
            let new = try prepare(zip, sha256: asset.sha256, in: folder)
            try verify(new, bundleID: bundleID, version: release.version, current: current, running: app)
            return Staged(folder: folder, app: new)
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    /// Compares the checksum and unpacks; returns the app inside.
    static func prepare(_ zip: URL, sha256 expected: String, in folder: URL) throws -> URL {
        guard try sha256(of: zip) == expected else { throw Failure.checksum }
        let unpacked = folder.appendingPathComponent("new", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure.unpack }
        return unpacked.appendingPathComponent("\(UpdateLogic.appName).app", isDirectory: true)
    }

    static func sha256(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
    }

    /// Info.plist (bundle id, version, macOS requirement) and code signature, including the nested helper. An app signed
    /// with a certificate only accepts a successor that satisfies its own designated requirement (the same identity); an
    /// ad-hoc signed app has no identity, so then only an intact signature with the same identifier can be demanded.
    static func verify(_ new: URL, bundleID: String, version: String, current: String, running: URL) throws {
        let isLink = (try? new.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? true
        guard !isLink, let data = try? Data(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw Failure.rejected(.wrongApp) }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        if let why = UpdateLogic.check(info: info, bundleID: bundleID, version: version, current: current,
                                       system: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") {
            throw Failure.rejected(why)
        }
        var requirements: [SecRequirement] = []
        var identifier: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(bundleID)\"" as CFString, [], &identifier) == errSecSuccess,
              let identifier else { throw Failure.signature }
        requirements.append(identifier)
        if let same = try identityRequirement(of: running) { requirements.append(same) }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code else { throw Failure.signature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        for requirement in requirements {
            guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw Failure.signature }
        }
    }

    /// The designated requirement of a certificate-signed app; nil for an ad-hoc signed or unsigned one.
    private static func identityRequirement(of app: URL) throws -> SecRequirement? {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let certificates = info[kSecCodeInfoCertificates as String] as? [Any], !certificates.isEmpty
        else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement
        else { throw Failure.signature }
        return requirement
    }

    /// Two renames; if the second one fails, the previous app goes back to its place.
    static func swap(_ app: URL, with staged: Staged) throws {
        let files = FileManager.default
        let backup = staged.folder.appendingPathComponent("previous.app", isDirectory: true)
        try files.moveItem(at: app, to: backup)
        do {
            try files.moveItem(at: staged.app, to: app)
        } catch {
            do { try files.moveItem(at: backup, to: app) } catch { throw Failure.notRestored(backup.path) }
            throw error
        }
    }

    /// Removes the temporary folder, but never while it may hold the only copy of the app.
    static func discard(_ staged: Staged, app: URL) {
        if FileManager.default.fileExists(atPath: app.path) { try? FileManager.default.removeItem(at: staged.folder) }
    }

    /// Opens the app at `app` as soon as this process has ended.
    static func relaunchAfterQuit(_ app: URL) throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 150 ]; do sleep 0.2; n=$((n+1)); done; exec /usr/bin/open \"$2\"",
                           "relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try shell.run()
    }

    // MARK: Network

    /// Refuses a redirect that leaves HTTPS.
    final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            var next = request
            next.setValue(SelfUpdateInstaller.language, forHTTPHeaderField: "Accept-Language")
            completionHandler(request.url?.scheme == "https" ? next : nil)
        }
    }

    /// Fixed, so URLSession does not add the user's system languages.
    private static let language = "en"

    static func request(_ url: URL, current: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("\(UpdateLogic.appName)/\(current)", forHTTPHeaderField: "User-Agent")
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
        return request
    }

    private static func download(_ url: URL, to file: URL, current: String) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (temporary, response) = try await session.download(for: request(url, current: current, timeout: 60),
                                                                   delegate: HTTPSOnly())
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
            try FileManager.default.moveItem(at: temporary, to: file)
        } catch {
            throw Failure.download
        }
    }

    /// The newest published release. Throws when GitHub cannot be reached or the answer is unusable.
    static func latestRelease(current: String) async throws -> UpdateLogic.Release {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var query = request(UpdateLogic.apiURL, current: current, timeout: 15)
        query.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: query, delegate: HTTPSOnly())
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = UpdateLogic.parse(data)
        else { throw Failure.download }
        return release
    }
}
