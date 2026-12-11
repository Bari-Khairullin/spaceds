import CryptoKit
import Darwin
import Foundation
import Security

enum AppUpdate {
    private static let repository = "Bari-Khairullin/spaceds"
    private static let archiveName = "SpaceDS.zip"

    struct Prepared {
        let directory: URL
        let bundle: URL

        func install(at destination: URL, relaunch: () throws -> Void) throws {
            do {
                try Self.swap(bundle, destination)
            } catch {
                discard()
                throw error
            }
            do {
                try relaunch()
            } catch {
                do {
                    try Self.swap(bundle, destination)
                } catch {
                    throw AppError.message("Could not restore the previous SpaceDS app at \(bundle.path).")
                }
                discard()
                throw error
            }
        }

        func discard() {
            try? FileManager.default.removeItem(at: directory)
        }

        private static func swap(_ source: URL, _ destination: URL) throws {
            guard renameatx_np(AT_FDCWD, source.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let state: String
        }

        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    static func prepare(for installed: URL, version current: String, identifier: String) async throws -> Prepared? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw AppError.message("GitHub did not return a release response.")
        }
        if status == 404 { return nil }
        guard status == 200 else { throw AppError.message("GitHub could not check for updates (HTTP \(status)).") }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        guard release.tagName.hasPrefix("v"),
              let version = versionNumbers(String(release.tagName.dropFirst())),
              let installedVersion = versionNumbers(current) else {
            throw AppError.message("Could not read the SpaceDS release version.")
        }
        guard installedVersion.lexicographicallyPrecedes(version) else { return nil }
        guard let asset = release.assets.first(where: { $0.name == archiveName && $0.state == "uploaded" }),
              let digest = asset.digest, digest.hasPrefix("sha256:"),
              let download = URL(string: "https://github.com/\(repository)/releases/download/\(release.tagName)/\(archiveName)") else {
            throw AppError.message("The GitHub release is missing a verifiable SpaceDS.zip.")
        }
        let (archive, downloadResponse) = try await session.download(from: download)
        let files = FileManager.default
        defer { try? files.removeItem(at: archive) }
        guard (downloadResponse as? HTTPURLResponse)?.statusCode == 200, downloadResponse.url?.scheme == "https",
              try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size,
              try checksum(of: archive) == digest else {
            throw AppError.message("The downloaded update did not match the GitHub release.")
        }

        let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: installed, create: true)
        do {
            let unpack = Process()
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unpack.arguments = ["-x", "-k", archive.path, directory.path]
            try unpack.run()
            unpack.waitUntilExit()
            guard unpack.terminationStatus == 0 else { throw AppError.message("Could not unpack the update.") }
            let candidate = directory.appending(path: "SpaceDS.app", directoryHint: .isDirectory)
            try verify(candidate, replacing: installed, identifier: identifier,
                       version: String(release.tagName.dropFirst()))
            return Prepared(directory: directory, bundle: candidate)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func versionNumbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        return numbers.count == parts.count ? numbers : nil
    }

    private static func checksum(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 65_536), !data.isEmpty {
            hash.update(data: data)
        }
        return "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func verify(_ candidate: URL, replacing installed: URL, identifier: String, version: String) throws {
        let values = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false,
              let bundle = Bundle(url: candidate), bundle.bundleIdentifier == identifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "SpaceDS",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AppError.message("The update does not contain the expected SpaceDS app and version.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate),
                                         nil) == errSecSuccess else {
            throw AppError.message("The update’s code signature could not be verified.")
        }
        var installedCode: SecStaticCode?
        if SecStaticCodeCreateWithPath(installed as CFURL, [], &installedCode) == errSecSuccess,
           let installedCode, let team = teamIdentifier(installedCode), teamIdentifier(code) != team {
            throw AppError.message("The update was signed by a different developer team.")
        }
    }

    private static func teamIdentifier(_ code: SecStaticCode) -> String? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
              == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
