import AppKit
import SwiftUI

/// 主窗口的视觉基元。颜色保持系统语义；渐变与材质只用于状态反馈，不给整窗铺彩色。
enum UpdraftStyle {
    static let accent = Color(red: 0.36, green: 0.35, blue: 0.88)
    static let accentSecondary = Color(red: 0.49, green: 0.23, blue: 0.93)

    static let accentGradient = LinearGradient(
        colors: [accent, accentSecondary],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// 升级主按钮：渐变填充 + 按下回弹。系统 `.borderedProminent` 只有一个平色，
/// 和列表里「升级到哪个版本」的强调色串不成一套。
struct UpgradeButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 5)
            .background(UpdraftStyle.accentGradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(
                color: UpdraftStyle.accent.opacity(isEnabled ? 0.30 : 0),
                radius: configuration.isPressed ? 2 : 5,
                y: configuration.isPressed ? 1 : 2
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 操作条上的进度条。整窗只保留主按钮一处渐变，这里用胶囊 + 纯强调色。
struct GradientProgressBar: View {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(UpdraftStyle.accent)
                    .frame(width: max(geo.size.width * min(max(value, 0), 1), value > 0 ? 4 : 0))
            }
        }
        .frame(width: 110, height: 5)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: value)
        .accessibilityLabel("升级进度")
        .accessibilityValue("\(Int(value * 100))%")
    }
}

/// `NSWorkspace.icon(forFile:)` 是磁盘 + 系统服务往返，列表复用时不能每行重取。
enum AppIconCache {
    private static var icons: [String: NSImage] = [:]

    @MainActor
    static func icon(for path: String) -> NSImage? {
        if let cached = icons[path] { return cached }
        // 纯命令行 cask 指向 Caskroom 目录，取出来的只是文件夹图标，不如不用。
        guard path.hasSuffix(".app") else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 64, height: 64)
        icons[path] = image
        return image
    }
}

struct AppRowView: View {
    let update: AppUpdate
    @ObservedObject var store: UpdateStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    /// 本条正在被升级任务处理。
    private var isUpgrading: Bool {
        guard let job = store.job, job.isRunning else { return false }
        return job.items.contains { $0.id == update.id && $0.state == .running }
    }

    /// 本条已在本轮任务里处理完。
    private var finishedState: UpgradeJob.ItemState? {
        guard let job = store.job else { return nil }
        return job.items.first { $0.id == update.id }?.state
    }

    private var action: InstallAction { update.installAction }

    var body: some View {
        HStack(spacing: 12) {
            icon

            VStack(alignment: .leading, spacing: 3) {
                Text(update.app.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                metadata
            }

            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .background(rowBackground)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button("在访达中显示") { store.reveal(update.app) }
            if let feed = feedURL {
                Button("复制更新源地址") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(feed.absoluteString, forType: .string)
                }
            }
            if update.result.release?.releaseNotesURL != nil {
                Button("查看更新说明") { store.openReleaseNotes(update) }
            }
            if update.result.release?.downloadURL != nil {
                Button("在浏览器中打开下载页") { store.openDownload(for: update) }
            }
            if case .updateAvailable = update.result {
                if store.isIgnored(update.app) {
                    Button("撤销忽略") { store.undoIgnore(for: update.app) }
                } else {
                    Button("忽略此更新") { store.ignoreUpdates(for: update.app) }
                }
            }
        }
    }

    @ViewBuilder
    private var metadata: some View {
        HStack(spacing: 6) {
            if let release = update.result.release {
                let versions = release.displayVersions(for: update.app)
                Text(versions.from)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(versions.to)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(UpdraftStyle.accent)
                if let size = release.size, size > 0 {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(AppUpdate.formatBytes(size))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                if let actual = update.app.currentVersion, release.hasStaleLedger(actualVersion: actual) {
                    Text("实际已装 \(actual)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                }
                Text("· \(update.app.source.badge)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                if store.isIgnored(update.app) {
                    Text("· 已忽略")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text(update.detailText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .lineLimit(1)
    }

    /// 行本身透明，悬停时只铺一层极淡的底色，不再有卡片外壳。
    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isHovering ? Color.primary.opacity(0.04) : Color.clear)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
    }

    private var feedURL: URL? {
        switch update.app.source {
        case .sparkle(let url): return url
        default: return nil
        }
    }

    private var icon: some View {
        Group {
            if let image = AppIconCache.icon(for: update.app.path.path) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(iconBackground)
                    .overlay(
                        Text(update.app.initial)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(iconForeground)
                    )
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .overlay(alignment: .bottomTrailing) { signatureBadge }
    }

    /// 签名状态收成图标右下角的小徽章，不再占用标题行。
    @ViewBuilder
    private var signatureBadge: some View {
        if update.result.release?.edSignature != nil, update.app.canVerifySignature {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.green)
                .frame(width: 12, height: 12)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                .help("更新源提供 Ed25519 签名，安装前会校验")
                .accessibilityLabel("已签名")
        }
    }

    private var iconBackground: Color {
        switch update.group {
        case .updateAvailable: return Color.orange.opacity(0.16)
        case .upToDate: return Color.green.opacity(0.14)
        case .unsupported: return Color.secondary.opacity(0.12)
        }
    }

    private var iconForeground: Color {
        switch update.group {
        case .updateAvailable: return Color.orange
        case .upToDate: return Color.green
        case .unsupported: return Color.secondary
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if showsStatus {
            status
                .transition(.scale(scale: 0.92).combined(with: .opacity))
                .animation(
                    reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.72),
                    value: finishedState
                )
        } else if store.isIgnored(update.app) {
            Button("撤销忽略") { store.undoIgnore(for: update.app) }
                .controlSize(.small)
        } else if case .updateAvailable = update.result {
            actionView
        }
    }

    /// 只有这几种终态 / 运行态占用固定状态位，pending 仍然露出升级按钮。
    private var showsStatus: Bool {
        if isUpgrading { return true }
        guard let state = finishedState else { return false }
        switch state {
        case .succeeded, .failed, .skipped: return true
        case .pending, .running: return false
        }
    }

    @ViewBuilder
    private var status: some View {
        if isUpgrading {
            HStack(spacing: 7) {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(UpdraftStyle.accent)
                    .frame(width: 72)
                Text(store.job?.phase?.phase.title ?? "执行中")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 160, alignment: .trailing)
        } else if case .succeeded = finishedState {
            Label("已升级", systemImage: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.green)
        } else if case .failed(let reason) = finishedState {
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .trailing)
        } else if case .skipped(let reason) = finishedState {
            Label(reason, systemImage: "minus.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actionView: some View {
        switch action {
        case .homebrew, .replaceBundle:
            Button(action.buttonTitle) { store.startUpgrade(update) }
                .buttonStyle(UpgradeButtonStyle())
                .disabled(store.job?.isRunning == true)

        case .openInstaller, .openDownload:
            Button(action.buttonTitle) { store.openDownload(for: update) }
                .controlSize(.small)
                .disabled(store.job?.isRunning == true)

        case .manual:
            Text("—")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
    }
}
