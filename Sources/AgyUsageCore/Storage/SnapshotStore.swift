import Foundation

/// Atomic JSON snapshot store shared between the main app and WidgetKit extension.
public final class SnapshotStore: Sendable {
    public static let appGroupID = "group.com.beomi.AgyUsageWidget"
    public static let fileName = "quota_snapshot.json"
    public static let shared = SnapshotStore()

    private let fileURL: URL

    public init(baseDirectoryURL: URL? = nil, fileManager: FileManager = .default) {
        if let baseDirectoryURL {
            self.fileURL = baseDirectoryURL.appendingPathComponent(Self.fileName, isDirectory: false)
        } else {
            let directory = Self.resolveSharedDirectory(fileManager: fileManager)
            self.fileURL = directory.appendingPathComponent(Self.fileName, isDirectory: false)
        }
    }

    public var snapshotFileURL: URL {
        fileURL
    }

    public func save(_ snapshot: QuotaSnapshot) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    public func load() -> QuotaSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(QuotaSnapshot.self, from: data)
    }

    private static func resolveSharedDirectory(fileManager: FileManager) -> URL {
        if let containerURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return containerURL
        }
        let home = fileManager.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent(appGroupID, isDirectory: true)
    }
}
