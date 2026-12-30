import Foundation

/// 单个应用的检查结果。
public enum UpdateResult: Equatable, Codable, Sendable {
    case upToDate(latest: String)
    case updateAvailable(ReleaseInfo)
    case unsupported(reason: String)
    case failed(reason: String)

    public var release: ReleaseInfo? {
        guard case .updateAvailable(let release) = self else { return nil }
        return release
    }
}

/// 点下「更新」按钮之后会发生什么。界面据此选按钮文案，用户点之前就知道后果。
public enum InstallAction: Equatable, Sendable {
    /// 交给 Homebrew，能真正一键升完。
    case homebrew(token: String)
    /// 下载安装包 → 校验签名 → 备份 → 替换 App 包。
    case replaceBundle
    /// `.pkg` 需要管理员密码，只能打开系统安装器。
    case openInstaller
    /// 只打开下载页 / 更新说明。
    case openDownload
    /// 没有可用的自动动作。
    case manual

    /// 是否由本工具自己完成安装。
    public var isAutomated: Bool {
        switch self {
        case .homebrew, .replaceBundle: return true
        case .openInstaller, .openDownload, .manual: return false
        }
    }

    public var buttonTitle: String {
        switch self {
        case .homebrew, .replaceBundle: return "升级"
        case .openInstaller: return "打开安装器"
        case .openDownload: return "下载"
        case .manual: return "—"
        }
    }
}

/// 检查结果 + 对应的应用，UI 直接消费这个类型。
public struct AppUpdate: Identifiable, Equatable, Codable, Sendable {
    public let app: AppInfo
    public var result: UpdateResult
    public var checkedAt: Date

    public var id: String { app.id }

    public init(app: AppInfo, result: UpdateResult, checkedAt: Date = Date()) {
        self.app = app
        self.result = result
        self.checkedAt = checkedAt

        // brew 由账本判定过期，磁盘版本相同也可能需要修正账本。
        if case .homebrewCask = app.source { return }
        guard let release = result.release, let current = app.currentVersion,
              Version(release.version) == Version(current) else { return }
        if case .sparkle = app.source,
           let latestBuild = VersionComparison.buildNumber(release.buildVersion),
           let currentBuild = VersionComparison.buildNumber(app.buildVersion), latestBuild > currentBuild {
            return
        }
        self.result = .upToDate(latest: release.version)
    }

    /// 列表排序：先按分组，再按名称。
    ///
    /// 全量检查与增量刷新共用同一个比较器——两条路径各写一份的话，
    /// 一次局部刷新就会让列表顺序莫名其妙地变一下。
    public static func listOrder(_ left: AppUpdate, _ right: AppUpdate) -> Bool {
        if left.group != right.group { return left.group.rawValue < right.group.rawValue }
        return left.app.name.localizedStandardCompare(right.app.name) == .orderedAscending
    }

    /// 检查结果换了，应用本身没变（只是又探了一次）。
    public func replacing(result: UpdateResult, at date: Date = Date()) -> AppUpdate {
        AppUpdate(app: app, result: result, checkedAt: date)
    }

    /// 列表分组。
    public var group: UpdateGroup {
        switch result {
        case .updateAvailable: return .updateAvailable
        case .upToDate: return .upToDate
        case .unsupported, .failed: return .unsupported
        }
    }

    /// 点按钮之后会发生什么。
    ///
    /// 判定偏保守：任何一环拿不到确凿依据就降级为「只打开下载页」，
    /// 绝不在信息不全的情况下往 `/Applications` 里写文件。
    public var installAction: InstallAction {
        guard case .updateAvailable(let release) = result else { return .manual }

        switch app.source {
        case .homebrewCask(let token):
            return .homebrew(token: token)

        case .sparkle, .electron:
            guard release.downloadURL != nil else {
                return release.releaseNotesURL != nil ? .openDownload : .manual
            }
            // 没有 Bundle ID 就无法确认下载到的包到底是不是这个应用，不能自动替换。
            guard app.bundleID != nil else { return .openDownload }
            // 必须是可写入的应用目录里的 .app 包。
            guard Self.isReplaceable(app.path) else { return .openDownload }

            switch release.packageKind {
            case .dmg, .zip: return .replaceBundle
            case .pkg: return .openInstaller
            case .unknown: return .openDownload
            }
        case .appStore, .githubRelease, .microsoftAutoUpdate, .unsupported:
            return release.downloadURL != nil ? .openDownload : .manual
        }
    }

    /// 只有 `/Applications` 与 `~/Applications` 里的 `.app` 才允许被本工具替换。
    ///
    /// 允许放在子目录里（有人喜欢把 `/Applications` 分文件夹整理），
    /// 但不允许嵌在另一个 `.app` 内部——那种情况下的"替换"语义是不清楚的。
    public static func isReplaceable(_ path: URL) -> Bool {
        guard path.pathExtension == "app" else { return false }
        let standardized = path.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let allowed = ["/Applications/", "\(home)/Applications/"]
        guard let root = allowed.first(where: { standardized.hasPrefix($0) }) else { return false }
        return !standardized.dropFirst(root.count).contains(".app/")
    }

    /// 行内副标题：`Sparkle · 1.3.5 → 1.4.4 · 109 MB`
    ///
    /// 升级起点取 `release.upgradeFrom` 而不是直接读 `app.currentVersion`：
    /// Homebrew 的升级起点是它账本里记的版本，两者不一致时要如实说出来。
    public var detailText: String {
        var parts: [String] = [app.source.badge]

        switch result {
        case .updateAvailable(let release):
            let versions = release.displayVersions(for: app)
            parts.append("\(versions.from) → \(versions.to)")
            // 账本滞后时补一句。不补的话，这条会显示成 `6.17.0 → 6.17.0`——
            // 两个数字相同却挂在「可更新」组里，看起来像是版本号算错了。
            if release.hasStaleLedger(actualVersion: app.currentVersion),
               let actual = app.currentVersion {
                parts.append("brew 记录滞后，实际已装 \(actual)")
            }
            if let size = release.size, size > 0 {
                parts.append(Self.formatBytes(size))
            }
        case .upToDate:
            parts.append("已是最新 \(app.currentVersion ?? "")")
        case .unsupported(let reason):
            parts.append(reason)
        case .failed(let reason):
            parts.append("检查失败 · \(reason)")
        }

        return parts.joined(separator: " · ")
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

public enum UpdateGroup: Int, CaseIterable, Codable, Sendable, Identifiable {
    case updateAvailable
    case upToDate
    case unsupported

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .updateAvailable: return "可更新"
        case .upToDate: return "已是最新"
        case .unsupported: return "无法自动检测"
        }
    }

    public var symbol: String {
        switch self {
        case .updateAvailable: return "arrow.up.circle"
        case .upToDate: return "checkmark.circle"
        case .unsupported: return "hand.raised"
        }
    }
}

/// 侧栏导航项：三个分组之外加一个「全部」。
public enum SidebarNav: String, CaseIterable, Sendable, Identifiable {
    case all
    case updateAvailable
    case upToDate
    case unsupported

    public var id: String { rawValue }

    public var group: UpdateGroup? {
        switch self {
        case .all: return nil
        case .updateAvailable: return .updateAvailable
        case .upToDate: return .upToDate
        case .unsupported: return .unsupported
        }
    }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .updateAvailable, .upToDate, .unsupported:
            guard let group else { return "" }
            return group.title
        }
    }

    public var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .updateAvailable, .upToDate, .unsupported:
            guard let group else { return "" }
            return group.symbol
        }
    }

    /// 按侧栏顺序移动若干项，首尾夹紧、不环绕——与 macOS 原生侧栏一致。
    public func advanced(by offset: Int) -> SidebarNav {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return self }
        return all[min(max(index + offset, 0), all.count - 1)]
    }
}
