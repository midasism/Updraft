import Foundation
import OSLog

/// appcast.xml 里的一个版本条目。
public struct AppcastItem: Equatable, Sendable {
    public var shortVersion: String?
    public var buildVersion: String?
    /// 完整安装包的地址。
    ///
    /// 注意：绝不能是 `<sparkle:deltas>` 里的增量补丁。补丁（魔数 `spk!`）只是
    /// 新旧版本之间的二进制差分，必须由 Sparkle 拿着旧包来应用，单独下载装不上。
    public var downloadURL: URL?
    public var size: Int64?
    /// `sparkle:edSignature`，Ed25519 签名，用于下载后校验安装包真伪。
    public var edSignature: String?
    public var releaseNotesURL: URL?
    public var minimumSystemVersion: String?
    /// `sparkle:channel`。空表示默认通道；`Beta` 这类非空值不该压过正式版。
    public var channel: String?
    /// 该版本提供了几个增量补丁。仅用于展示，不参与下载。
    public var deltaCount: Int

    public init(
        shortVersion: String? = nil,
        buildVersion: String? = nil,
        downloadURL: URL? = nil,
        size: Int64? = nil,
        edSignature: String? = nil,
        releaseNotesURL: URL? = nil,
        minimumSystemVersion: String? = nil,
        channel: String? = nil,
        deltaCount: Int = 0
    ) {
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.downloadURL = downloadURL
        self.size = size
        self.edSignature = edSignature
        self.releaseNotesURL = releaseNotesURL
        self.minimumSystemVersion = minimumSystemVersion
        self.channel = channel
        self.deltaCount = deltaCount
    }

    /// 版本号缺失时用 RSS 的 `<title>` 兜底。
    public var titleFallback: String? = nil

    public var displayVersion: String? {
        shortVersion ?? titleFallback ?? buildVersion
    }

    /// 系统版本不够的话 Sparkle 自己也会跳过这个条目，我们提前过滤，避免报出装不上的"更新"。
    public func isEligible(for operatingSystem: OperatingSystemVersion) -> Bool {
        guard let raw = minimumSystemVersion, !raw.isEmpty else { return true }
        let required = Version(raw)
        let current = [operatingSystem.majorVersion, operatingSystem.minorVersion, operatingSystem.patchVersion]
        let requiredNumbers = required.numbers
        for index in 0..<max(requiredNumbers.count, current.count) {
            let left = index < requiredNumbers.count ? requiredNumbers[index] : 0
            let right = index < current.count ? current[index] : 0
            if left != right { return left < right }
        }
        return true
    }
}

public struct Appcast: Equatable, Sendable {
    public var channelTitle: String?
    public var items: [AppcastItem]

    public init(channelTitle: String? = nil, items: [AppcastItem] = []) {
        self.channelTitle = channelTitle
        self.items = items
    }

    /// 挑出最新的条目：优先按构建号整数比，回退到点分版本号。
    ///
    /// 带 `sparkle:channel` 的条目（PopClip 的 Beta 就是）只给订阅了该通道的人。
    /// 默认安装走的是没写 channel 的正式版；只有整份 feed 都没有正式版时，才退回通道条目。
    public func latestItem(eligibleFor operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> AppcastItem? {
        let eligible = items.filter { $0.isEligible(for: operatingSystem) }
        let systemPool = eligible.isEmpty ? items : eligible
        let stable = systemPool.filter { ($0.channel ?? "").isEmpty }
        let pool = stable.isEmpty ? systemPool : stable

        let withBuild = pool.compactMap { item -> (AppcastItem, Int)? in
            guard let raw = item.buildVersion?.trimmingCharacters(in: .whitespaces), let value = Int(raw) else { return nil }
            return (item, value)
        }
        if let best = withBuild.max(by: { $0.1 < $1.1 }) {
            return best.0
        }

        return pool.max { left, right in
            Version(left.displayVersion ?? "") < Version(right.displayVersion ?? "")
        }
    }
}

/// 基于 `XMLParser` 的 appcast 解析。
///
/// 关闭命名空间处理后，`elementName` 会保留 `sparkle:` 前缀，因此按前缀归一化即可，
/// 不必为解析引入第三方 XML 依赖。
///
/// 这里有个必须守住的规则：`<sparkle:deltas>` 里面也挂着 `<enclosure>`，但它们指向的是
/// 增量补丁，不是安装包。AlDente / IINA / Rectangle 这些应用的 appcast 里，
/// 补丁条目排在正式包**后面**，一旦按"后写覆盖先写"处理，界面上就会显示补丁的地址和体积
/// （表现为"下载下来是个 .delta 文件，装不了"）。因此这里做两件事：
/// 记录 `deltas` 的嵌套深度并忽略其中的 `enclosure`，同时让正式包的字段**先到先得**。
public enum AppcastParser {
    public static func parse(_ xml: String) -> Appcast {
        guard let data = xml.data(using: .utf8) else { return Appcast() }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        let success = parser.parse()
        if !success, let error = parser.parserError {
            Log.probe.warning("XMLParser 解析失败: \(error.localizedDescription)")
        }
        return Appcast(channelTitle: delegate.channelTitle, items: delegate.items)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var channelTitle: String?
        var items: [AppcastItem] = []

        private var current: AppcastItem?
        private var currentTitle: String?
        private var buffer = ""
        /// 大于 0 表示正处在 `<sparkle:deltas>` 里面。
        private var deltaDepth = 0

        private func normalized(_ name: String) -> String {
            let bare = name.split(separator: ":").last.map(String.init) ?? name
            return bare.lowercased()
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            buffer = ""

            switch normalized(elementName) {
            case "item":
                current = AppcastItem()
                currentTitle = nil
                deltaDepth = 0

            case "deltas":
                if current != nil { deltaDepth += 1 }

            case "enclosure":
                guard current != nil else { break }

                // 增量补丁：只记数，绝不写入下载字段。
                if deltaDepth > 0 {
                    current?.deltaCount += 1
                    break
                }

                // 完整包：先到先得，避免被同一 item 里的其他 enclosure 覆盖。
                if current?.downloadURL == nil,
                   let raw = attributeDict["url"],
                   let url = URL(string: raw) {
                    current?.downloadURL = url
                }
                if current?.size == nil,
                   let raw = attributeDict["length"],
                   let size = Int64(raw) {
                    current?.size = size
                }
                if current?.edSignature == nil,
                   let raw = attributeDict["sparkle:edSignature"] {
                    current?.edSignature = raw
                }
                if current?.shortVersion == nil,
                   let raw = attributeDict["sparkle:shortVersionString"] {
                    current?.shortVersion = raw
                }
                if current?.buildVersion == nil,
                   let raw = attributeDict["sparkle:version"] {
                    current?.buildVersion = raw
                }

            case "releasenoteslink":
                guard current != nil else { break }
                if let raw = attributeDict["sparkle:url"] ?? attributeDict["url"],
                   let url = URL(string: raw) {
                    current?.releaseNotesURL = url
                }

            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = ""

            switch normalized(elementName) {
            case "item":
                if var item = current {
                    item.titleFallback = currentTitle
                    items.append(item)
                }
                current = nil
                currentTitle = nil
                deltaDepth = 0

            case "deltas":
                if deltaDepth > 0 { deltaDepth -= 1 }

            case "title":
                if current != nil {
                    currentTitle = text.isEmpty ? nil : text
                } else if !text.isEmpty {
                    channelTitle = text
                }

            case "shortversionstring":
                if current != nil, !text.isEmpty { current?.shortVersion = text }

            case "version":
                // 只认条目内的 sparkle:version，channel 级的版本号代表不了任何东西。
                if current != nil, !text.isEmpty { current?.buildVersion = text }

            case "minimumsystemversion":
                if current != nil, !text.isEmpty { current?.minimumSystemVersion = text }

            case "channel":
                // RSS 自己的 <channel> 包着所有 item，那时 current 是 nil，不能写进去。
                if current != nil, !text.isEmpty { current?.channel = text }

            case "releasenoteslink":
                if current != nil, current?.releaseNotesURL == nil, !text.isEmpty,
                   let url = URL(string: text) {
                    current?.releaseNotesURL = url
                }

            default:
                break
            }
        }
    }
}
