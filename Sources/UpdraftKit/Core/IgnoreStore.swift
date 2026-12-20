import Foundation

/// 用户忽略的更新。与检查缓存 `state-v2.json` 分开存放：
/// 检查结果仍记录探测真相，忽略只决定「算不算可更新」。
///
/// 身份用应用路径（与 `AppInfo.id` 相同）。寿命是这个应用，直到撤销；
/// 之后查出更新的版本也不会重新进入可更新集合。
public struct IgnoreStore: Sendable {
    public struct Snapshot: Codable, Sendable {
        public var paths: [String]

        public init(paths: [String]) {
            self.paths = paths
        }
    }

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent(SelfUpdateIdentity.supportDirectoryName, isDirectory: true)
                .appendingPathComponent("ignored-updates.json")
        }
    }

    /// 与列表、增量刷新共用的身份：标准化后的路径。
    public static func key(for app: AppInfo) -> String {
        app.path.standardizedFileURL.path
    }

    public func load() -> Set<String> {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else { return [] }
        return Set(snapshot.paths)
    }

    public func save(_ paths: Set<String>) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let snapshot = Snapshot(paths: paths.sorted())
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func contains(_ app: AppInfo, in paths: Set<String>? = nil) -> Bool {
        (paths ?? load()).contains(Self.key(for: app))
    }

    /// 从检查结果里拿出当前仍算「可更新」的条目。
    public func updatable(in updates: [AppUpdate], ignored: Set<String>? = nil) -> [AppUpdate] {
        let paths = ignored ?? load()
        return updates.filter { update in
            update.group == .updateAvailable && !paths.contains(Self.key(for: update.app))
        }
    }
}
