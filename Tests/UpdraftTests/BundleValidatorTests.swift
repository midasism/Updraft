import XCTest
@testable import UpdraftKit

/// Bundle ID 变更与签名主体变化的放行规则。
/// SwitchHosts 靠同一 Team ID 改名；zyfun 两边都没有 Team ID，只能靠应用名一致；
/// Typora 本机是无 Team ID 的旧证书，官方包换成了 Developer ID。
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
        XCTAssertTrue(
            Installer.allowsBundleIdentifierChange(
                from: nil, to: nil, oldName: "zyfun", newName: "zyfun"
            ),
            "两边都没有 Team ID 时，应用名一致才允许改 Bundle ID"
        )
        XCTAssertFalse(
            Installer.allowsBundleIdentifierChange(
                from: nil, to: nil, oldName: "zyfun", newName: "Other"
            )
        )
        XCTAssertFalse(
            Installer.allowsBundleIdentifierChange(
                from: nil, to: "9HWK5273G4", oldName: "zyfun", newName: "zyfun"
            ),
            "旧包没有 Team ID、新包有 Team ID 时，不能只靠改名放行"
        )
    }

    func testIdentityContinuityCoversRenameAndSignerUpgrade() {
        XCTAssertTrue(
            Installer.allowsIdentityContinuity(
                oldBundleID: "SwitchHosts",
                newBundleID: "net.oldj.switchhosts",
                oldTeam: "J5J6USUX2F",
                newTeam: "J5J6USUX2F",
                oldName: "SwitchHosts",
                newName: "SwitchHosts",
                oldAuthority: "Developer ID Application: Yingjie Wu (J5J6USUX2F)",
                newAuthority: "Developer ID Application: Hangzhou Tongming Technology Company Limited (J5J6USUX2F)",
                signatureVerified: false
            )
        )
        XCTAssertTrue(
            Installer.allowsIdentityContinuity(
                oldBundleID: "com.zyfun.player",
                newBundleID: "com.github.zyfun",
                oldTeam: nil,
                newTeam: nil,
                oldName: "zyfun",
                newName: "zyfun",
                oldAuthority: nil,
                newAuthority: nil,
                signatureVerified: false
            )
        )
        XCTAssertTrue(
            Installer.allowsIdentityContinuity(
                oldBundleID: "abnerworks.Typora",
                newBundleID: "abnerworks.Typora",
                oldTeam: nil,
                newTeam: "9HWK5273G4",
                oldName: "Typora",
                newName: "Typora",
                oldAuthority: "Antibiotics",
                newAuthority: "Developer ID Application: Abner Lee (9HWK5273G4)",
                signatureVerified: false
            )
        )
        XCTAssertFalse(
            Installer.allowsIdentityContinuity(
                oldBundleID: "com.example.app",
                newBundleID: "com.example.app",
                oldTeam: "AAAAAAAAAA",
                newTeam: "BBBBBBBBBB",
                oldName: "App",
                newName: "App",
                oldAuthority: "Developer ID Application: Old (AAAAAAAAAA)",
                newAuthority: "Developer ID Application: New (BBBBBBBBBB)",
                signatureVerified: false
            )
        )
        XCTAssertFalse(
            Installer.allowsIdentityContinuity(
                oldBundleID: "com.zyfun.player",
                newBundleID: "com.github.zyfun",
                oldTeam: nil,
                newTeam: nil,
                oldName: "zyfun",
                newName: "Other",
                oldAuthority: nil,
                newAuthority: nil,
                signatureVerified: false
            )
        )
    }

    func testAllowsUpgradeFromUnteamedCertToDeveloperID() {
        XCTAssertTrue(
            Installer.allowsSignerTransition(
                oldTeam: nil,
                newTeam: "9HWK5273G4",
                oldAuthority: "Antibiotics",
                newAuthority: "Developer ID Application: Abner Lee (9HWK5273G4)",
                signatureVerified: false
            )
        )
        XCTAssertFalse(
            Installer.allowsSignerTransition(
                oldTeam: nil,
                newTeam: nil,
                oldAuthority: "Antibiotics",
                newAuthority: "Some Other Self Signed",
                signatureVerified: false
            ),
            "两边都没有 Team ID 时，证书变化仍要拦住"
        )
        XCTAssertFalse(
            Installer.allowsSignerTransition(
                oldTeam: "AAAAAAAAAA",
                newTeam: "BBBBBBBBBB",
                oldAuthority: "Developer ID Application: Old (AAAAAAAAAA)",
                newAuthority: "Developer ID Application: New (BBBBBBBBBB)",
                signatureVerified: false
            )
        )
        XCTAssertTrue(
            Installer.allowsSignerTransition(
                oldTeam: "AAAAAAAAAA",
                newTeam: "BBBBBBBBBB",
                oldAuthority: "Developer ID Application: Old (AAAAAAAAAA)",
                newAuthority: "Developer ID Application: New (BBBBBBBBBB)",
                signatureVerified: true
            )
        )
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

    func testValidateAllowsUnsignedRenameWhenAppNamesMatch() async throws {
        let oldApp = try makeSignedApp(
            name: "zyfun", bundleID: "com.zyfun.player", version: "3.3.9", identity: "-", bundleName: "zyfun"
        )
        let newApp = try makeSignedApp(
            name: "zyfun-new", bundleID: "com.github.zyfun", version: "3.4.7", identity: "-", bundleName: "zyfun"
        )
        let target = AppInfo(
            name: "zyfun",
            bundleID: "com.zyfun.player",
            path: oldApp,
            currentVersion: "3.3.9",
            buildVersion: nil,
            source: .electron(feedURL: nil)
        )

        var warnings: [String] = []
        let version = try await Installer().validate(
            stagedApp: newApp,
            target: target,
            advertisedVersion: "3.4.7",
            signature: .skipped(reason: "test"),
            warnings: &warnings
        )
        XCTAssertEqual(version, "3.4.7")
        XCTAssertTrue(warnings.contains(where: { $0.contains("com.github.zyfun") }))
    }

    func testValidateAllowsTyporaStyleSignerUpgrade() async throws {
        let source = URL(fileURLWithPath: "/Applications/Typora.app")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw XCTSkip("本机没有 Typora，跳过真实证书升级用例")
        }
        let oldIdentity = await Installer.signingIdentity(of: source)
        guard oldIdentity.teamID == nil, oldIdentity.authority == "Antibiotics" else {
            throw XCTSkip("本机 Typora 已不是 Antibiotics 旧证书，跳过")
        }

        let oldApp = root.appendingPathComponent("Typora-old.app", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: oldApp)

        let dmg = URL(fileURLWithPath: "/tmp/updraft-bundle-audit/pkgs/Typora-1.14.18.dmg")
        guard FileManager.default.fileExists(atPath: dmg.path) else {
            throw XCTSkip("没有官方 Typora 安装包，跳过")
        }
        let mnt = root.appendingPathComponent("typora-mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mnt, withIntermediateDirectories: true)
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mnt.path, dmg.path]
        try attach.run()
        attach.waitUntilExit()
        XCTAssertEqual(attach.terminationStatus, 0)
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mnt.path]
            try? detach.run()
            detach.waitUntilExit()
        }

        let staged = root.appendingPathComponent("Typora-new.app", isDirectory: true)
        try FileManager.default.copyItem(at: mnt.appendingPathComponent("Typora.app"), to: staged)

        let target = AppInfo(
            name: "Typora",
            bundleID: "abnerworks.Typora",
            path: oldApp,
            currentVersion: "1.9.4",
            buildVersion: nil,
            source: .sparkle(feedURL: URL(string: "https://typora.io/releases/macos.xml"))
        )
        var warnings: [String] = []
        let version = try await Installer().validate(
            stagedApp: staged,
            target: target,
            advertisedVersion: "1.14.18",
            signature: .skipped(reason: "该应用未公布签名公钥"),
            warnings: &warnings
        )
        XCTAssertEqual(version, "1.14.18")
        XCTAssertTrue(warnings.contains(where: { $0.contains("Antibiotics") || $0.contains("Developer ID") }))
    }

    func testSameVersionRequiresNewerBuildInActualBundle() async throws {
        let id = "com.example.test"
        let old = try makeSignedApp(name: "Old", bundleID: id, version: "5.4.2", identity: "-", build: "55009")
        let target = AppInfo(
            name: "Test", bundleID: id, path: old, currentVersion: "5.4.2",
            buildVersion: "55009", source: .sparkle(feedURL: nil)
        )
        let installer = Installer()
        var warnings: [String] = []
        let new = try makeSignedApp(name: "New", bundleID: id, version: "5.4.2", identity: "-", build: "55106")
        let version = try await installer.validate(
            stagedApp: new, target: target, advertisedVersion: "5.4.2", advertisedBuild: "55106",
            signature: .skipped(reason: "test"), warnings: &warnings
        )
        XCTAssertEqual(version, "5.4.2")

        try await installer.verifyInstalled(path: new, bundleID: id, expectedVersion: version, expectedBuild: "55106")
        do {
            try await installer.verifyInstalled(path: old, bundleID: id, expectedVersion: version, expectedBuild: "55106")
            XCTFail("校验替换结果时应识别留下的旧构建")
        } catch Installer.InstallError.validationFailed(let reason) {
            XCTAssertTrue(reason.contains("构建号"))
        }

        let rejected: [(String, String?)] = [
            ("5.4.2", "55009"), ("5.4.2", "55008"), ("5.4.2", nil), ("5.4.1", "55106"), ("5.4.2", "55105")
        ]
        for (index, pair) in rejected.enumerated() {
            let staged = try makeSignedApp(
                name: "Invalid\(index)", bundleID: id, version: pair.0, identity: "-", build: pair.1
            )
            do {
                _ = try await installer.validate(
                    stagedApp: staged, target: target, advertisedVersion: "5.4.2", advertisedBuild: "55106",
                    signature: .skipped(reason: "test"), warnings: &warnings
                )
                XCTFail("不应放行 \(pair)")
            } catch Installer.InstallError.validationFailed(let reason) {
                XCTAssertTrue(reason.contains("不高于") || reason.contains("构建号"))
            }
        }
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

    private func makeSignedApp(
        name: String,
        bundleID: String,
        version: String,
        identity: String,
        bundleName: String? = nil,
        build: String? = nil
    ) throws -> URL {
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

        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": name,
            "CFBundleShortVersionString": version,
            "CFBundlePackageType": "APPL"
        ]
        if let bundleName {
            plist["CFBundleName"] = bundleName
        }
        plist["CFBundleVersion"] = build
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
