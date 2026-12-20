import XCTest
@testable import UpdraftKit

/// 忽略更新：从「可更新」集合拿掉，撤销后恢复，重启仍在。
///
/// 身份用路径（与 `AppInfo.id` 相同）：本机有命令行 cask 没有 bundleID，
/// 也有两个 .app 共用同一个 bundleID。寿命是这个应用，直到撤销；更新的版本不重现。
/// 忽略名单单独落盘，不写进 `state-v2.json`。
@MainActor
final class IgnoreUpdateTests: XCTestCase {
    private var root: URL!
    private var cacheURL: URL!
    private var ignoreURL: URL!
    private var cache: StateCache!
    private var ignores: IgnoreStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("IgnoreUpdateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        cacheURL = root.appendingPathComponent("state-v2.json")
        ignoreURL = root.appendingPathComponent("ignored-updates.json")
        cache = StateCache(fileURL: cacheURL)
        ignores = IgnoreStore(fileURL: ignoreURL)
    }

    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private func app(
        _ name: String,
        path: String? = nil,
        bundleID: String? = "com.example.app",
        version: String = "1.0"
    ) -> AppInfo {
        AppInfo(
            name: name,
            bundleID: bundleID,
            path: URL(fileURLWithPath: path ?? "/Applications/\(name).app"),
            currentVersion: version,
            buildVersion: nil,
            source: .sparkle(feedURL: URL(string: "https://example.com/appcast.xml"))
        )
    }

    private func available(_ name: String, version: String = "2.0", path: String? = nil, bundleID: String? = "com.example.app") -> AppUpdate {
        AppUpdate(
            app: app(name, path: path, bundleID: bundleID),
            result: .updateAvailable(ReleaseInfo(version: version, downloadURL: URL(string: "https://example.com/\(name).dmg")))
        )
    }

    private func makeStore(rows: [AppUpdate]) -> UpdateStore {
        cache.save(.init(updates: rows, savedAt: Date(), lastFullCheckAt: Date()))
        return UpdateStore(engine: CheckEngine(), cache: cache, ignores: ignores)
    }

    private func names(in updates: [AppUpdate]) -> [String] {
        updates.map(\.app.name).sorted()
    }

    // MARK: - 出口共用同一份可更新集合

    func testIgnoreRemovesAppFromEveryUpdatableExit() {
        let keep = available("Keep")
        let skip = available("Skip")
        let store = makeStore(rows: [keep, skip, AppUpdate(app: app("Current"), result: .upToDate(latest: "1.0"))])

        store.ignoreUpdates(for: skip.app)

        let expected = ["Keep"]
        XCTAssertEqual(names(in: store.updates(in: .updateAvailable)), expected, "主窗口可更新列表")
        XCTAssertEqual(store.updateCount, 1, "侧栏 / 底栏数字")
        XCTAssertEqual(
            names(in: HeadlessCheck.updatable(in: store.updates, ignores: ignores)),
            expected,
            "--check 可更新分组"
        )
        XCTAssertEqual(
            names(in: InstallCommand.automatedCandidates(in: store.updates, ignores: ignores)),
            expected,
            "--install-all / 全部升级"
        )
        XCTAssertEqual(
            names(in: store.updates(in: .updateAvailable)),
            expected,
            "--job 与通知取样都读这份列表"
        )
    }

    func testUndoRestoresEveryUpdatableExit() {
        let keep = available("Keep")
        let skip = available("Skip")
        let store = makeStore(rows: [keep, skip])

        store.ignoreUpdates(for: skip.app)
        store.undoIgnore(for: skip.app)

        let expected = ["Keep", "Skip"]
        XCTAssertEqual(names(in: store.updates(in: .updateAvailable)), expected)
        XCTAssertEqual(store.updateCount, 2)
        XCTAssertEqual(names(in: HeadlessCheck.updatable(in: store.updates, ignores: ignores)), expected)
        XCTAssertEqual(names(in: InstallCommand.automatedCandidates(in: store.updates, ignores: ignores)), expected)
    }

    func testIgnoreSurvivesRestart() {
        let skip = available("Skip")
        let keep = available("Keep")
        let first = makeStore(rows: [keep, skip])
        first.ignoreUpdates(for: skip.app)

        let restarted = UpdateStore(engine: CheckEngine(), cache: cache, ignores: IgnoreStore(fileURL: ignoreURL))
        XCTAssertEqual(names(in: restarted.updates(in: .updateAvailable)), ["Keep"])
        XCTAssertEqual(restarted.updateCount, 1)
        XCTAssertTrue(restarted.isIgnored(skip.app))
    }

    // MARK: - 缓存与忽略名单分开

    func testIgnoreDoesNotRewriteCheckCache() throws {
        let skip = available("Skip")
        let store = makeStore(rows: [skip, available("Keep")])
        store.ignoreUpdates(for: skip.app)

        let snapshot = try XCTUnwrap(cache.load())
        XCTAssertEqual(snapshot.updates.count, 2)
        XCTAssertEqual(
            snapshot.updates.first { $0.app.name == "Skip" }?.result,
            skip.result,
            "检查缓存仍记录真实探测结果"
        )

        let ignoreData = try Data(contentsOf: ignoreURL)
        let cacheText = try String(contentsOf: cacheURL, encoding: .utf8)
        XCTAssertFalse(cacheText.contains("ignored"), "忽略名单不能写进 state-v2.json")
        XCTAssertFalse(ignoreData.isEmpty)
    }

    // MARK: - 身份与寿命

    func testIdentityIsPathNotBundleID() {
        let left = available("GameViewer", path: "/Applications/GameViewer.app", bundleID: "com.netease.uuremote")
        let right = available("UURemote", path: "/Applications/UURemote.app", bundleID: "com.netease.uuremote")
        let store = makeStore(rows: [left, right])

        store.ignoreUpdates(for: left.app)

        XCTAssertEqual(names(in: store.updates(in: .updateAvailable)), ["UURemote"])
        XCTAssertTrue(store.isIgnored(left.app))
        XCTAssertFalse(store.isIgnored(right.app), "同一 bundleID 的另一份安装不能被连带忽略")
    }

    func testCLICaskWithoutBundleIDCanBeIgnoredByPath() {
        let cask = AppInfo.commandLineCask(token: "ngrok", installedVersion: "3.0")
        let row = AppUpdate(app: cask, result: .updateAvailable(ReleaseInfo(version: "3.1")))
        let store = makeStore(rows: [row, available("Keep")])

        store.ignoreUpdates(for: cask)

        XCTAssertEqual(names(in: store.updates(in: .updateAvailable)), ["Keep"])
        XCTAssertTrue(store.isIgnored(cask))
    }

    func testNewerVersionDoesNotReappear() {
        let skip = available("Skip", version: "2.0")
        let store = makeStore(rows: [skip, available("Keep")])
        store.ignoreUpdates(for: skip.app)

        cache.save(.init(
            updates: [
                skip.replacing(result: .updateAvailable(ReleaseInfo(version: "3.0", downloadURL: URL(string: "https://example.com/Skip.dmg")))),
                available("Keep")
            ],
            savedAt: Date(),
            lastFullCheckAt: Date()
        ))
        let reloaded = UpdateStore(engine: CheckEngine(), cache: cache, ignores: IgnoreStore(fileURL: ignoreURL))

        XCTAssertEqual(names(in: reloaded.updates(in: .updateAvailable)), ["Keep"], "忽略的是这个应用，不是这一版")
        XCTAssertEqual(reloaded.updateCount, 1)
    }

    func testIgnoredAppStaysOutOfUpdatableAfterRecheckShapedReload() {
        let skip = available("Skip")
        let store = makeStore(rows: [skip, available("Keep")])
        store.ignoreUpdates(for: skip.app)

        cache.save(.init(
            updates: [available("Skip", version: "2.1"), available("Keep"), available("New")],
            savedAt: Date(),
            lastFullCheckAt: Date()
        ))
        let reloaded = UpdateStore(engine: CheckEngine(), cache: cache, ignores: IgnoreStore(fileURL: ignoreURL))

        XCTAssertEqual(names(in: reloaded.updates(in: .updateAvailable)), ["Keep", "New"])
        XCTAssertEqual(reloaded.updateCount, 2)
    }
}
