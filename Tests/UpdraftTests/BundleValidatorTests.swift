import XCTest
@testable import UpdraftKit

/// Bundle ID 变更的放行规则：只有新旧包 Team ID 相同且非空才允许。
/// SwitchHosts 4.2.0 → 5.0.3 就是这种合法改名；没有 Team ID 的包不能靠这条放行。
final class BundleValidatorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundleValidatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func testAllowsBundleIDChangeOnlyWhenTeamIDsMatchAndArePresent() {
        XCTAssertTrue(Installer.allowsBundleIdentifierChange(from: "J5J6USUX2F", to: "J5J6USUX2F"))
        XCTAssertFalse(Installer.allowsBundleIdentifierChange(from: "J5J6USUX2F", to: "OTHERTEAM1"))
        XCTAssertFalse(Installer.allowsBundleIdentifierChange(from: "J5J6USUX2F", to: nil))
        XCTAssertFalse(Installer.allowsBundleIdentifierChange(from: nil, to: nil), "没有 Team ID 不能放行改名")
        XCTAssertFalse(Installer.allowsBundleIdentifierChange(from: "", to: ""))
        XCTAssertFalse(Installer.allowsBundleIdentifierChange(from: nil, to: "J5J6USUX2F"))
    }

    func testValidateRejectsBundleIDChangeWhenTeamIDMissing() async throws {
        let oldApp = try makeSignedApp(name: "Old", bundleID: "SwitchHosts", version: "4.2.0", identity: "-")
        let newApp = try makeSignedApp(name: "New", bundleID: "net.oldj.switchhosts", version: "5.0.3", identity: "-")
        let target = makeTarget(path: oldApp, bundleID: "SwitchHosts", version: "4.2.0")

        var warnings: [String] = []
        do {
            _ = try await Installer().validate(
                stagedApp: newApp,
                target: target,
                advertisedVersion: "5.0.3",
                signature: .skipped(reason: "test"),
                warnings: &warnings
            )
            XCTFail("没有 Team ID 时，Bundle ID 变更必须拒绝")
        } catch let error as Installer.InstallError {
            XCTAssertTrue(
                error.localizedDescription.contains("不一致"),
                "应继续报 Bundle ID 不一致，实际是 \(error.localizedDescription)"
            )
        }
    }

    func testValidateAllowsBundleIDChangeWhenTeamIDMatches() async throws {
        guard let identity = developmentIdentityHash() else {
            throw XCTSkip("本机没有可用的代码签名身份，无法构造带 Team ID 的测试包")
        }

        let oldApp = try makeSignedApp(name: "Old", bundleID: "SwitchHosts", version: "4.2.0", identity: identity)
        let newApp = try makeSignedApp(name: "New", bundleID: "net.oldj.switchhosts", version: "5.0.3", identity: identity)
        let oldTeam = await Installer.signingIdentity(of: oldApp).teamID
        let newTeam = await Installer.signingIdentity(of: newApp).teamID
        XCTAssertEqual(oldTeam, newTeam)
        XCTAssertNotNil(oldTeam)

        let target = makeTarget(path: oldApp, bundleID: "SwitchHosts", version: "4.2.0")
        var warnings: [String] = []
        let version = try await Installer().validate(
            stagedApp: newApp,
            target: target,
            advertisedVersion: "5.0.3",
            signature: .skipped(reason: "test"),
            warnings: &warnings
        )

        XCTAssertEqual(version, "5.0.3")
        XCTAssertTrue(
            warnings.contains(where: { $0.contains("Bundle ID") && $0.contains("net.oldj.switchhosts") }),
            "放行改名时必须留下警告，实际警告：\(warnings)"
        )
    }

    func testVerifyInstalledAcceptsRenamedBundleID() async throws {
        let installed = try makeSignedApp(
            name: "SwitchHosts",
            bundleID: "net.oldj.switchhosts",
            version: "5.0.3",
            identity: "-"
        )

        try await Installer().verifyInstalled(
            path: installed,
            bundleID: "net.oldj.switchhosts",
            expectedVersion: "5.0.3"
        )

        do {
            try await Installer().verifyInstalled(
                path: installed,
                bundleID: "SwitchHosts",
                expectedVersion: "5.0.3"
            )
            XCTFail("安装后校验必须核对新包自己的 Bundle ID，不能继续拿旧 ID")
        } catch let error as Installer.InstallError {
            XCTAssertTrue(error.localizedDescription.contains("Bundle ID"))
        }
    }

    // MARK: - fixtures

    private func makeTarget(path: URL, bundleID: String, version: String) -> AppInfo {
        AppInfo(
            name: "SwitchHosts",
            bundleID: bundleID,
            path: path,
            currentVersion: version,
            buildVersion: nil,
            source: .electron(feedURL: nil)
        )
    }

    private func makeSignedApp(name: String, bundleID: String, version: String, identity: String) throws -> URL {
        let app = root.appendingPathComponent("\(name).app", isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)

        let binary = macOS.appendingPathComponent(name)
        let clang = Process()
        clang.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        clang.arguments = ["-x", "c", "-", "-o", binary.path]
        let stdin = Pipe()
        clang.standardInput = stdin
        try clang.run()
        stdin.fileHandleForWriting.write(Data("int main(){return 0;}\n".utf8))
        try stdin.fileHandleForWriting.close()
        clang.waitUntilExit()
        XCTAssertEqual(clang.terminationStatus, 0, "测试用可执行文件编译失败")

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": name,
            "CFBundleShortVersionString": version,
            "CFBundlePackageType": "APPL"
        ]
        try PropertyListSerialization
            .data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", identity, app.path]
        try sign.run()
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0, "测试包签名失败")
        return app
    }

    private func developmentIdentityHash() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-identity", "-v", "-p", "codesigning"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[1].count == 40 {
                return String(parts[1])
            }
        }
        return nil
    }
}
