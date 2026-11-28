import CryptoKit
import Foundation

/// Lightweight semantic version comparator supporting formats like "1.0", "v1.0.1", "2.1.3-beta".
public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let raw: String
    public let components: [Int]

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let strippedPrefix = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        let corePart = strippedPrefix.split(separator: "-", maxSplits: 1).first.map(String.init) ?? strippedPrefix
        let parts = corePart.split(separator: ".")
        guard !parts.isEmpty else { return nil }

        var parsed: [Int] = []
        for part in parts {
            guard let num = Int(part), num >= 0 else { return nil }
            parsed.append(num)
        }
        self.raw = strippedPrefix
        self.components = parsed
    }

    public var description: String { raw }

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let maxCount = max(lhs.components.count, rhs.components.count)
        for idx in 0..<maxCount {
            let l = idx < lhs.components.count ? lhs.components[idx] : 0
            let r = idx < rhs.components.count ? rhs.components[idx] : 0
            if l != r { return false }
        }
        return true
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let maxCount = max(lhs.components.count, rhs.components.count)
        for idx in 0..<maxCount {
            let l = idx < lhs.components.count ? lhs.components[idx] : 0
            let r = idx < rhs.components.count ? rhs.components[idx] : 0
            if l != r { return l < r }
        }
        return false
    }
}

/// Metadata for a GitHub release candidate suitable for self-updating.
public struct ReleaseUpdateInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let releasePageURL: URL
    public let zipAssetName: String
    public let zipDownloadURL: URL
    public let checksumDownloadURL: URL?

    public init(
        tagName: String,
        version: SemanticVersion,
        releasePageURL: URL,
        zipAssetName: String,
        zipDownloadURL: URL,
        checksumDownloadURL: URL?
    ) {
        self.tagName = tagName
        self.version = version
        self.releasePageURL = releasePageURL
        self.zipAssetName = zipAssetName
        self.zipDownloadURL = zipDownloadURL
        self.checksumDownloadURL = checksumDownloadURL
    }
}

public enum UpdateCheckError: LocalizedError, Sendable, Equatable {
    case httpError(Int)
    case invalidReleasePayload
    case noCompatibleAsset
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case codeSignatureInvalid(String)
    case destinationNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .httpError(let code):
            return "GitHub Releases returned HTTP \(code)."
        case .invalidReleasePayload:
            return "Unable to parse GitHub release metadata."
        case .noCompatibleAsset:
            return "Latest release does not contain a compatible macOS .zip archive."
        case .checksumMismatch:
            return "Downloaded update failed SHA-256 verification."
        case .extractionFailed(let detail):
            return "Failed to extract update archive: \(detail)"
        case .codeSignatureInvalid(let detail):
            return "Downloaded app failed code signature verification: \(detail)"
        case .destinationNotWritable(let path):
            return "Cannot update app at \(path) (not writable)."
        }
    }
}

/// Client for checking the latest GitHub Release and verifying download checksums.
public actor GitHubReleaseClient {
    public static let defaultRepo = "Beomi/agy-usage-widget"

    private struct GitHubReleaseDTO: Decodable {
        struct AssetDTO: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: String
        let draft: Bool?
        let prerelease: Bool?
        let assets: [AssetDTO]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case draft
            case prerelease
            case assets
        }
    }

    private let repo: String
    private let session: URLSession

    public init(repo: String = GitHubReleaseClient.defaultRepo, session: URLSession = .shared) {
        self.repo = repo
        self.session = session
    }

    public func fetchLatestRelease(preferredArch: String = GitHubReleaseClient.currentArch) async throws -> ReleaseUpdateInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw UpdateCheckError.invalidReleasePayload
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AgyUsageWidget-Updater", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidReleasePayload
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.httpError(http.statusCode)
        }

        return try Self.parseRelease(data, preferredArch: preferredArch)
    }

    public func downloadData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("AgyUsageWidget-Updater", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidReleasePayload
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateCheckError.httpError(http.statusCode)
        }
        return data
    }

    public static func parseRelease(_ data: Data, preferredArch: String = GitHubReleaseClient.currentArch) throws -> ReleaseUpdateInfo {
        guard let dto = try? JSONDecoder().decode(GitHubReleaseDTO.self, from: data),
              let version = SemanticVersion(dto.tagName),
              let htmlURL = URL(string: dto.htmlURL) else {
            throw UpdateCheckError.invalidReleasePayload
        }

        let assets = dto.assets ?? []
        let zipAssets = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        let selectedZip = zipAssets.first(where: { $0.name.localizedCaseInsensitiveContains(preferredArch) })
            ?? zipAssets.first(where: { $0.name.localizedCaseInsensitiveContains("universal") })
            ?? zipAssets.first

        guard let zipAsset = selectedZip,
              let zipURL = URL(string: zipAsset.browserDownloadURL) else {
            throw UpdateCheckError.noCompatibleAsset
        }

        let checksumAsset = assets.first(where: {
            $0.name.localizedCaseInsensitiveContains("sha256")
        })
        let checksumURL = checksumAsset.flatMap { URL(string: $0.browserDownloadURL) }

        return ReleaseUpdateInfo(
            tagName: dto.tagName,
            version: version,
            releasePageURL: htmlURL,
            zipAssetName: zipAsset.name,
            zipDownloadURL: zipURL,
            checksumDownloadURL: checksumURL
        )
    }

    /// Parses a `shasum -a 256` file and returns the expected hex digest for `fileName`, if present.
    public static func expectedSHA256(for fileName: String, in checksumText: String) -> String? {
        for rawLine in checksumText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            var candidateName = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if candidateName.hasPrefix("*") {
                candidateName = String(candidateName.dropFirst())
            }
            if candidateName == fileName || URL(fileURLWithPath: candidateName).lastPathComponent == fileName {
                return hash
            }
        }
        return nil
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "universal"
        #endif
    }
}
