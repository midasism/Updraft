import Foundation

/// 安装包校验：代码签名、签名主体一致性、Bundle ID 比对。
extension Installer {
    func validate(
        stagedApp: URL,
        target: AppInfo,
        advertisedVersion: String,
        advertisedBuild: String? = nil,
        signature: SignatureVerifier.Outcome,
        warnings: inout [String]
    ) async throws -> String {
        guard let bundleID = target.bundleID else {
            throw InstallError.validationFailed("目标应用没有 Bundle ID")
        }
        guard let stagedBundleID = Self.bundleIdentifier(of: stagedApp) else {
            throw InstallError.validationFailed(
                "安装包的 Bundle ID 是 空，与目标应用 \(bundleID) 不一致"
            )
        }

        let packageVersion = Self.plistValue("CFBundleShortVersionString", in: stagedApp)
        let stagedVersion = packageVersion ?? advertisedVersion
        let installedVersion = Self.plistValue("CFBundleShortVersionString", in: target.path) ?? target.currentVersion
        if let current = installedVersion, !current.isEmpty, Version(stagedVersion) <= Version(current) {
            // 同版必须用两个实际包的构建号证明升级，不能只相信 appcast 或上次扫描。
            guard case .sparkle = target.source,
                  let packageVersion, Version(packageVersion) == Version(current),
                  Version(packageVersion) == Version(advertisedVersion),
                  let oldBuild = VersionComparison.buildNumber(Self.plistValue("CFBundleVersion", in: target.path)),
                  let newBuild = VersionComparison.buildNumber(Self.plistValue("CFBundleVersion", in: stagedApp)),
                  newBuild > oldBuild else {
                throw InstallError.validationFailed("安装包版本 \(stagedVersion) 不高于当前版本 \(current)")
            }
            if let advertisedBuild, VersionComparison.buildNumber(advertisedBuild) != newBuild {
                throw InstallError.validationFailed("安装包构建号 \(newBuild) 与更新源宣称的 \(advertisedBuild) 不一致")
            }
        }
        if Version(stagedVersion) != Version(advertisedVersion) {
            warnings.append("包内版本 \(stagedVersion) 与更新源宣称的 \(advertisedVersion) 不一致")
        }

        // 代码签名：先严格，严格不过再退到普通校验。
        let strict = await Self.verifyCodeSignature(stagedApp, deep: true)
        if !strict.ok {
            let plain = await Self.verifyCodeSignature(stagedApp, deep: false)
            guard plain.ok else {
                throw InstallError.validationFailed("代码签名无效：\(strict.detail)")
            }
            warnings.append("严格代码签名校验未通过，已退到普通校验（包完整性仍然有效）")
        }

        let previous = await Self.signingIdentity(of: target.path)
        let incoming = await Self.signingIdentity(of: stagedApp)
        let oldName = Self.plistValue("CFBundleName", in: target.path) ?? target.name
        let newName = Self.plistValue("CFBundleName", in: stagedApp)
        guard Self.allowsIdentityContinuity(
            oldBundleID: bundleID,
            newBundleID: stagedBundleID,
            oldTeam: previous.teamID,
            newTeam: incoming.teamID,
            oldName: oldName,
            newName: newName,
            oldAuthority: previous.authority,
            newAuthority: incoming.authority,
            signatureVerified: signature.isVerified
        ) else {
            if stagedBundleID != bundleID {
                throw InstallError.validationFailed(
                    "安装包的 Bundle ID 是 \(stagedBundleID)，与目标应用 \(bundleID) 不一致"
                )
            }
            if let oldTeam = previous.teamID, !oldTeam.isEmpty, incoming.teamID != oldTeam {
                throw InstallError.validationFailed(
                    "签名主体发生变化（\(oldTeam) → \(incoming.teamID ?? "无")），且无法校验开发者签名"
                )
            }
            throw InstallError.validationFailed(
                "签名证书发生变化（\(previous.authority ?? "无") → \(incoming.authority ?? "无")），且无法校验开发者签名"
            )
        }
        if stagedBundleID != bundleID {
            let continuity = previous.teamID?.isEmpty == false
                ? "签名主体仍为 \(previous.teamID ?? "")"
                : "应用名仍为 \(oldName)"
            warnings.append("Bundle ID 由 \(bundleID) 变为 \(stagedBundleID)，\(continuity)")
        }
        if let oldTeam = previous.teamID, !oldTeam.isEmpty, incoming.teamID != oldTeam {
            warnings.append(
                signature.isVerified
                    ? "签名主体由 \(oldTeam) 变为 \(incoming.teamID ?? "无")，但开发者签名校验已通过"
                    : "签名主体由 \(oldTeam) 变为 \(incoming.teamID ?? "无")"
            )
        } else if previous.teamID == nil,
                  let oldAuthority = previous.authority,
                  let newAuthority = incoming.authority,
                  oldAuthority != newAuthority {
            warnings.append("签名证书由「\(oldAuthority)」变为「\(newAuthority)」")
        }

        return stagedVersion
    }

    /// 统一的产品连续性：Bundle ID、Team ID、应用名、签名主体一起判断。
    static func allowsIdentityContinuity(
        oldBundleID: String,
        newBundleID: String,
        oldTeam: String?,
        newTeam: String?,
        oldName: String?,
        newName: String?,
        oldAuthority: String?,
        newAuthority: String?,
        signatureVerified: Bool
    ) -> Bool {
        if oldBundleID != newBundleID {
            guard allowsBundleIdentifierChange(
                from: oldTeam, to: newTeam, oldName: oldName, newName: newName
            ) else { return false }
        }
        if let oldTeam, !oldTeam.isEmpty, newTeam != oldTeam {
            return allowsSignerTransition(
                oldTeam: oldTeam,
                newTeam: newTeam,
                oldAuthority: oldAuthority,
                newAuthority: newAuthority,
                signatureVerified: signatureVerified
            )
        }
        if (oldTeam ?? "").isEmpty,
           let oldAuthority, let newAuthority, oldAuthority != newAuthority {
            return allowsSignerTransition(
                oldTeam: oldTeam,
                newTeam: newTeam,
                oldAuthority: oldAuthority,
                newAuthority: newAuthority,
                signatureVerified: signatureVerified
            )
        }
        return true
    }

    /// Bundle ID 变了时的连续性：有 Team ID 必须前后相同；两边都没有 Team ID 时，应用名必须一致。
    static func allowsBundleIdentifierChange(
        from oldTeam: String?,
        to newTeam: String?,
        oldName: String? = nil,
        newName: String? = nil
    ) -> Bool {
        if let oldTeam, !oldTeam.isEmpty {
            return newTeam == oldTeam
        }
        // 旧包没有 Team ID 时，不接受“顺便换成有 Developer ID 的另一个标识”。
        if let newTeam, !newTeam.isEmpty { return false }
        guard let oldName, let newName, !oldName.isEmpty else { return false }
        return oldName == newName
    }

    /// 签名主体变化：EdDSA 通过可放行；本机无 Team ID、新包是 Developer ID 也视为升到官方签名。
    static func allowsSignerTransition(
        oldTeam: String?,
        newTeam: String?,
        oldAuthority: String?,
        newAuthority: String?,
        signatureVerified: Bool
    ) -> Bool {
        if signatureVerified { return true }
        if let oldTeam, !oldTeam.isEmpty {
            return newTeam == oldTeam
        }
        if let oldAuthority, let newAuthority, oldAuthority != newAuthority {
            // Typora 这类本机旧证书没有 Team ID，官方包换成 Developer ID，属于可信升级。
            return !(newTeam ?? "").isEmpty
        }
        return true
    }

    struct SignatureCheck {
        let ok: Bool
        let detail: String
    }

    static func verifyCodeSignature(_ app: URL, deep: Bool) async -> SignatureCheck {
        var arguments = ["--verify"]
        if deep { arguments.append("--deep") }
        arguments.append("--strict")
        arguments.append(app.path)

        let result = await ProcessRunner.run(executable: "/usr/bin/codesign", arguments: arguments)
        let output = result.stderr.isEmpty ? result.stdout : result.stderr
        return SignatureCheck(
            ok: result.succeeded,
            detail: output.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    struct SigningIdentity: Sendable {
        var identifier: String?
        var teamID: String?
        var authority: String?
    }

    static func signingIdentity(of app: URL) async -> SigningIdentity {
        let result = await ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["-dv", "--verbose=2", app.path]
        )
        let text = result.stderr.isEmpty ? result.stdout : result.stderr

        var identity = SigningIdentity()
        for line in text.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Identifier=") {
                identity.identifier = String(line.dropFirst("Identifier=".count))
            } else if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count))
                identity.teamID = value == "not set" ? nil : value
            } else if line.hasPrefix("Authority="), identity.authority == nil {
                identity.authority = String(line.dropFirst("Authority=".count))
            }
        }
        return identity
    }

    func verifyInstalled(path: URL, bundleID: String, expectedVersion: String, expectedBuild: String? = nil) async throws {
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw InstallError.validationFailed("替换后目标路径不存在")
        }
        guard Self.bundleIdentifier(of: path) == bundleID else {
            throw InstallError.validationFailed("替换后的 Bundle ID 不正确")
        }
        let version = Self.plistValue("CFBundleShortVersionString", in: path)
        guard let version, Version(version) >= Version(expectedVersion) else {
            throw InstallError.validationFailed("替换后的版本号是 \(version ?? "空")，低于预期")
        }
        if let expectedBuild, Self.plistValue("CFBundleVersion", in: path) != expectedBuild {
            throw InstallError.validationFailed("替换后的构建号与安装包不一致")
        }
        let check = await Self.verifyCodeSignature(path, deep: false)
        guard check.ok else {
            throw InstallError.validationFailed("替换后的包代码签名无效：\(check.detail)")
        }
    }
}
