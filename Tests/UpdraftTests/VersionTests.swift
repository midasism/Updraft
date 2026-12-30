import XCTest
@testable import UpdraftKit

final class VersionTests: XCTestCase {
    func testDottedNumbersCompare() {
        XCTAssertLessThan(Version("1.3.5"), Version("1.4.4"))
        XCTAssertLessThan(Version("1.9.0"), Version("1.10.0"))
        XCTAssertLessThan(Version("0.9.15"), Version("0.23.0"))
    }

    func testLeadingVAndTrailingZerosAreIgnored() {
        XCTAssertEqual(Version("v1.2.3"), Version("1.2.3"))
        XCTAssertEqual(Version("1.0"), Version("1.0.0"))
        XCTAssertFalse(Version("1.0.0") > Version("1.0"))
    }

    func testSuffixMarksPrerelease() {
        XCTAssertLessThan(Version("2.1.0-beta.2"), Version("2.1.0"))
        XCTAssertLessThan(Version("2.1.0-beta.1"), Version("2.1.0-beta.2"))
        XCTAssertGreaterThan(Version("2.1.0"), Version("2.1.0-rc1"))
    }

    func testBrewRevisionSuffix() {
        XCTAssertLessThan(Version("3.39.8"), Version("3.39.11"))
        XCTAssertEqual(Version("3.39.11,dy27whJwwmb,a"), Version("3.39.11"))
    }

    func testNonNumericSegmentsFallBackToZero() {
        XCTAssertEqual(Version("abc"), Version("0"))
        XCTAssertLessThan(Version("1.x.0"), Version("1.1.0"))
    }

    // MARK: - 比对策略

    func testBuildNumberWinsOverShortVersion() {
        // Sparkle 里 build 号是权威的，shortVersion 可能没变。
        let newer = VersionComparison.isNewer(
            latest: .init(shortVersion: "1.4.4", buildVersion: "168"),
            than: .init(shortVersion: "1.4.4", buildVersion: "166")
        )
        XCTAssertTrue(newer)
    }

    func testFallsBackToShortVersionWhenBuildIsNotInteger() {
        let newer = VersionComparison.isNewer(
            latest: .init(shortVersion: "1.4.4", buildVersion: "beta-x"),
            than: .init(shortVersion: "1.3.5", buildVersion: "beta-w")
        )
        XCTAssertTrue(newer)
    }

    func testReturnsFalseWhenNothingIsComparable() {
        let newer = VersionComparison.isNewer(
            latest: .init(shortVersion: nil, buildVersion: nil),
            than: .init(shortVersion: nil, buildVersion: nil)
        )
        XCTAssertFalse(newer)
    }

    func testSameVersionIsNotAnUpdate() {
        let newer = VersionComparison.isNewer(
            latest: .init(shortVersion: "1.4.4", buildVersion: "168"),
            than: .init(shortVersion: "1.4.4", buildVersion: "168")
        )
        XCTAssertFalse(newer)
    }

    @MainActor
    func testSameVersionCandidatesAndCachedResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = StateCache(fileURL: root.appendingPathComponent("state-v2.json"))
        let ignores = IgnoreStore(fileURL: root.appendingPathComponent("ignored.json"))
        func row(_ name: String, version: String = "5.4.2", build: String?) -> AppUpdate {
            let app = AppInfo(
                name: name, bundleID: "com.example.\(name)", path: URL(fileURLWithPath: "/Applications/\(name).app"),
                currentVersion: "5.4.2", buildVersion: "55009", source: .sparkle(feedURL: nil)
            )
            return AppUpdate(app: app, result: .updateAvailable(ReleaseInfo(
                version: version, buildVersion: build, downloadURL: URL(string: "https://example.com/Test.dmg")
            )))
        }
        let invalid = [
            row("Equal", build: "55009"), row("Lower", build: "55008"),
            row("Missing", build: nil), row("Invalid", version: "v5.4.2.0", build: "beta")
        ]
        for update in invalid {
            XCTAssertEqual(update.group, .upToDate)
            XCTAssertEqual(update.installAction, .manual)
        }
        let newer = row("Higher", build: "55106")
        let normal = row("Normal", version: "5.4.3", build: "55009")
        let release = try XCTUnwrap(newer.result.release)
        let plan = Installer().makePlan(app: newer.app, release: release)
        XCTAssertEqual(plan.fromVersion, "5.4.2 (55009)")
        XCTAssertEqual(plan.toVersion, "5.4.2 (55106)")
        XCTAssertEqual(newer.detailText, "Sparkle · 5.4.2 (55009) → 5.4.2 (55106)")
        XCTAssertEqual(normal.detailText, "Sparkle · 5.4.2 → 5.4.3")

        // 旧缓存仍可能把重复构建标成 updateAvailable。
        var stale = row("Stale", build: "55106")
        stale.result = .updateAvailable(ReleaseInfo(version: "5.4.2", buildVersion: "55009", downloadURL: release.downloadURL))
        cache.save(.init(updates: invalid + [stale, newer, normal], savedAt: Date()))
        let store = UpdateStore(engine: CheckEngine(), cache: cache, ignores: ignores)
        XCTAssertEqual(store.updates.count, 7)
        XCTAssertEqual(store.updateCount, 2)
        XCTAssertEqual(store.upToDateCount, 5)
        XCTAssertEqual(UpdateStore.automatedCandidates(in: store.updates).map(\.id), [newer.id, normal.id])
        XCTAssertEqual(InstallCommand.automatedCandidates(in: store.updates, ignores: ignores).map(\.id), [newer.id, normal.id])
        store.requestUpgrade(try XCTUnwrap(store.updates.first { $0.id == stale.id }))
        XCTAssertNil(store.job)
        store.requestUpgrade(newer)
        XCTAssertEqual(store.job?.items.first?.fromVersion, "5.4.2 (55009)")
        XCTAssertEqual(store.job?.items.first?.toVersion, "5.4.2 (55106)")
    }

    func testCachedBuildAlreadyInstalledOnDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("Sample.app")
        let contents = path.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": "com.example.Sample", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "2"]
        try PropertyListEncoder().encode(plist).write(to: contents.appendingPathComponent("Info.plist"))
        let app = AppInfo(
            name: "Sample", bundleID: "com.example.Sample", path: path, currentVersion: "1.0",
            buildVersion: "1", source: .sparkle(feedURL: nil)
        )
        let update = AppUpdate(app: app, result: .updateAvailable(ReleaseInfo(version: "1.0", buildVersion: "2")))
        let cache = StateCache(fileURL: root.appendingPathComponent("state-v2.json"))
        cache.save(.init(updates: [update], savedAt: Date()))
        let loaded = try XCTUnwrap(cache.load()?.updates.first)
        XCTAssertEqual(loaded.app.buildVersion, "2")
        XCTAssertEqual(loaded.result, .upToDate(latest: "1.0"))
    }
}
