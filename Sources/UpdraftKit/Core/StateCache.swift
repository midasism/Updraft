import Foundation

/// 检查结果落盘，冷启动先渲染缓存再后台刷新。
public struct StateCache: Sendable {
    public struct Snapshot: Codable, Sendable {
        public fileprivate(set) var updates: [AppUpdate]
        /// 这份快照的写入时间。增量刷新也会更新它，因此它**不等于**"上次全量检查"。
        public let savedAt: Date
        /// 上一次**全量**检查完成的时间，用于界面展示。
        ///
        /// 增量刷新只重查了少数几个条目，其余条目仍然是全量那一刻的结论；
        /// 拿 `savedAt` 去当"上次检查"对着没查过的应用撒谎。
        public let lastFullCheckAt: Date?
        /// 上一次全量检查**开始**的时间，用于每日去重。
        ///
        /// 不能拿完成时间代替：23:59 开始、00:01 结束的检查应满足前一天的计划，
        /// 不能因此把第二天 23:59 的检查也压掉。
        public let lastFullCheckStartedAt: Date?

        public init(
            updates: [AppUpdate],
            savedAt: Date,
            lastFullCheckAt: Date? = nil,
            lastFullCheckStartedAt: Date? = nil
        ) {
            self.updates = updates
            self.savedAt = savedAt
            self.lastFullCheckAt = lastFullCheckAt
            self.lastFullCheckStartedAt = lastFullCheckStartedAt
        }
    }

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent(SelfUpdateIdentity.supportDirectoryName, isDirectory: true)
                // v0.2 换了 UpdateResult 的形状，换文件名而不是让旧缓存解码失败再兜底，
                // 免得旧缓存被当成"检查结果为空"。
                .appendingPathComponent("state-v2.json")
        }
    }

    public func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var snapshot = try? decoder.decode(Snapshot.self, from: data) else { return nil }

        // Codable 不经过 AppUpdate.init。旧缓存也要复核同版更新，应用可能已自行升过构建。
        let scanner = AppScanner()
        let classifier = AppClassifier(caskIndex: nil)
        snapshot.updates = snapshot.updates.map { row in
            guard let release = row.result.release else { return row }
            var app = row.app
            if case .sparkle = app.source, let id = app.bundleID,
               let scanned = scanner.inspect(bundleAt: app.path), scanned.bundleID == id,
               let current = scanned.currentVersion, Version(current) == Version(release.version) {
                app = classifier.classify(scanned, trustedFallback: app.source)
            }
            return AppUpdate(app: app, result: row.result, checkedAt: row.checkedAt)
        }
        return snapshot
    }

    public func save(_ snapshot: Snapshot) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
