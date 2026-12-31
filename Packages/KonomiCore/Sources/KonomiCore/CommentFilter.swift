import Foundation

/// コメントのミュート判定 (本家 CommentUtils.isMutedComment と同じ条件・同じ順)。
/// 正規表現の準備に時間がかかるので、設定が変わったときだけ作り直して使い回す。
public struct CommentFilter: Sendable {
    private let settings: Settings
    private let userIDs: Set<String>
    private let keywords: [Keyword]

    public struct Settings: Equatable, Sendable {
        public var vulgar, abusive, bigSize, fixed, colored, consecutive, normalizes: Bool
        public var keywords: [MutedKeyword]
        public var userIDs: [String]

        public init(_ s: ClientSettings) {
            vulgar = s.mutesVulgar
            abusive = s.mutesAbusive
            bigSize = s.mutesBigSize
            fixed = s.mutesFixed
            colored = s.mutesColored
            consecutive = s.mutesConsecutive
            normalizes = s.normalizesMutedKeywords
            keywords = s.mutedKeywords
            userIDs = s.mutedUserIDs
        }
    }

    private struct Keyword: @unchecked Sendable {
        var match: MutedKeyword.Match
        var pattern: String
        var regex: NSRegularExpression?
    }

    public init(_ s: ClientSettings) { self.init(Settings(s)) }

    public init(_ s: Settings) {
        settings = s
        userIDs = Set(s.userIDs)
        keywords = s.keywords.filter { !$0.pattern.isEmpty }.map { k in
            Keyword(match: k.match, pattern: s.normalizes && k.match != .regex ? Self.normalize(k.pattern) : k.pattern,
                    regex: k.match == .regex ? try? NSRegularExpression(pattern: k.pattern) : nil)
        }
    }

    public func isMuted(_ c: LiveComment) -> Bool {
        if !c.userID.isEmpty, userIDs.contains(c.userID) { return true }
        // ニコ生の運営コマンド (/nicoad など)
        if c.premium == 3, Self.matches(Self.specialCommand, c.text) { return true }
        if settings.fixed, c.style.position != .scroll { return true }
        if settings.colored, c.style.color != "#FFEAEA" { return true }
        if settings.bigSize, c.style.size == .big { return true }
        if settings.vulgar, Self.matches(Self.vulgar, c.text) { return true }
        if settings.abusive, Self.matches(Self.abusive, c.text) { return true }
        if settings.consecutive, Self.matches(Self.consecutive, c.text) { return true }
        if !keywords.isEmpty {
            let text = settings.normalizes ? Self.normalize(c.text) : c.text
            for k in keywords {
                let hit = switch k.match {
                case .partial: text.contains(k.pattern)
                case .forward: text.hasPrefix(k.pattern)
                case .backward: text.hasSuffix(k.pattern)
                case .exact: text == k.pattern
                case .regex: k.regex.map { Self.matches($0, c.text) } ?? false
                }
                if hit { return true }
            }
        }
        return Self.matches(Self.statistics, c.text)
    }

    // MARK: 正規表現

    private nonisolated(unsafe) static let vulgar = decoded(CommentFilterPatterns.vulgar)
    private nonisolated(unsafe) static let abusive = decoded(CommentFilterPatterns.abusive)
    private nonisolated(unsafe) static let consecutive = regex(#"(.)\1{7,}"#)
    private nonisolated(unsafe) static let specialCommand = regex(#"^/[a-z][a-z0-9_-]*(?:\s|$)"#)
    private nonisolated(unsafe) static let statistics = regex(#"最高\d+米/|計\d+ＩＤ|総\d+米"#)

    private static func regex(_ p: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: p) }

    private static func decoded(_ base64: String) -> NSRegularExpression? {
        Data(base64Encoded: base64).flatMap { regex(String(decoding: $0, as: UTF8.self)) }
    }

    private static func matches(_ r: NSRegularExpression?, _ s: String) -> Bool {
        guard let r else { return false }
        return r.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
    }

    // MARK: 正規化

    private static let hyphens: Set<UInt32> = [
        0x02D7, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2043, 0x2212, 0x23AF, 0x23E4, 0x2500, 0x2501,
        0x2E3A, 0x2E3B, 0x30FC, 0xFF70, 0x007E, 0xFF5E, 0x301C,
    ]

    /// 全角・半角、丸囲み数字、ハイフンや長音の揺れ、大文字と小文字をそろえる。
    public static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for s in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch s.value {
            case 0x3000: out.append(" ")
            case 0xFF01...0xFF5D: out.append(Unicode.Scalar(s.value - 0xFEE0) ?? s)
            case let v where hyphens.contains(v): out.append("-")
            case 0x41...0x5A: out.append(Unicode.Scalar(s.value + 0x20) ?? s)
            default: out.append(s)
            }
        }
        return String(out)
    }
}

public extension ClientSettings {
    /// コメントの一覧から「このコメントをミュート」したとき (完全一致で足す)。
    mutating func mute(comment text: String) {
        let key = normalizesMutedKeywords ? CommentFilter.normalize(text) : text
        let exists = mutedKeywords.contains {
            $0.match == .exact && (normalizesMutedKeywords ? CommentFilter.normalize($0.pattern) : $0.pattern) == key
        }
        if !exists { mutedKeywords.append(MutedKeyword(match: .exact, pattern: text)) }
    }

    mutating func mute(userID: String) {
        if !userID.isEmpty, !mutedUserIDs.contains(userID) { mutedUserIDs.append(userID) }
    }
}
