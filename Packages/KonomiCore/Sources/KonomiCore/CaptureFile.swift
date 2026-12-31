import Foundation

/// キャプチャに埋め込む番組情報。サーバーはこれを読んでキャプチャを番組ごとにまとめる (本家 ICaptureExifData と同じ形)。
public struct CaptureMetadata: Codable, Sendable, Equatable {
    public var capturedAt: Date
    public var capturedPlaybackPosition: Double
    public var networkID: Int
    public var serviceID: Int
    public var eventID: Int
    public var title: String
    public var description: String
    public var startTime: Date
    public var endTime: Date?
    public var duration: Double?
    public var captionText: String?
    public var isCaptionComposited = false
    public var isCommentComposited = false

    public init(capturedAt: Date, position: Double, networkID: Int, serviceID: Int, eventID: Int, title: String,
                description: String, startTime: Date, endTime: Date?, duration: Double?) {
        self.capturedAt = capturedAt
        capturedPlaybackPosition = position
        self.networkID = networkID
        self.serviceID = serviceID
        self.eventID = eventID
        self.title = title
        self.description = description
        self.startTime = startTime
        self.endTime = endTime
        self.duration = duration
    }

    enum CodingKeys: String, CodingKey {
        case title, description, duration
        case capturedAt = "captured_at"
        case capturedPlaybackPosition = "captured_playback_position"
        case networkID = "network_id"
        case serviceID = "service_id"
        case eventID = "event_id"
        case startTime = "start_time"
        case endTime = "end_time"
        case captionText = "caption_text"
        case isCaptionComposited = "is_caption_composited"
        case isCommentComposited = "is_comment_composited"
    }

    /// サーバーは項目の欠けを許さないので、値がないときも null を書く。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(capturedAt, forKey: .capturedAt)
        try c.encode(capturedPlaybackPosition, forKey: .capturedPlaybackPosition)
        try c.encode(networkID, forKey: .networkID)
        try c.encode(serviceID, forKey: .serviceID)
        try c.encode(eventID, forKey: .eventID)
        try c.encode(title, forKey: .title)
        try c.encode(description, forKey: .description)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(endTime, forKey: .endTime)
        try c.encode(duration, forKey: .duration)
        try c.encode(captionText, forKey: .captionText)
        try c.encode(isCaptionComposited, forKey: .isCaptionComposited)
        try c.encode(isCommentComposited, forKey: .isCommentComposited)
    }
}

/// JPEG に本家と同じ EXIF (XPComment に JSON) を入れる。
public enum CaptureExif {
    public static func insert(_ meta: CaptureMetadata, into jpeg: Data) throws -> Data {
        guard jpeg.count > 4, jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.startIndex + 1] == 0xD8 else { return jpeg }
        let app1 = try segment(meta)
        var out = Data([0xFF, 0xD8])
        out.append(app1)
        // 元からある APP0 / APP1 は捨てる
        var i = jpeg.startIndex + 2
        while i + 4 <= jpeg.endIndex, jpeg[i] == 0xFF, jpeg[i + 1] == 0xE0 || jpeg[i + 1] == 0xE1 {
            i += 2 + (Int(jpeg[i + 2]) << 8 | Int(jpeg[i + 3]))
        }
        out.append(jpeg[min(i, jpeg.endIndex)...])
        return out
    }

    static func segment(_ meta: CaptureMetadata) throws -> Data {
        let tiff = try tiff(meta)
        var out = Data([0xFF, 0xE1])
        let n = tiff.count + 8
        guard n <= 0xFFFF else { throw CocoaError(.fileWriteUnknown) }
        out.append(contentsOf: [UInt8(n >> 8), UInt8(n & 0xFF)])
        out.append(contentsOf: Array("Exif".utf8) + [0, 0])
        out.append(tiff)
        return out
    }

    private struct Entry {
        var tag: UInt16
        var type: UInt16
        var count: Int
        var data: [UInt8]
    }

    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }
    private static func ascii(_ tag: UInt16, _ s: String) -> Entry {
        let b = Array(s.utf8) + [0]
        return Entry(tag: tag, type: 2, count: b.count, data: b)
    }

    /// ビッグエンディアンの TIFF (0th IFD と Exif IFD)。
    private static func tiff(_ meta: CaptureMetadata) throws -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let time = f.string(from: meta.capturedAt)
        let json = String(decoding: try APIClient.encoder.encode(meta), as: UTF8.self)
        let comment = json.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }

        var zeroth: [Entry] = [
            Entry(tag: 0x011A, type: 5, count: 1, data: be32(72) + be32(1)),
            Entry(tag: 0x011B, type: 5, count: 1, data: be32(72) + be32(1)),
            Entry(tag: 0x0128, type: 3, count: 1, data: be16(2)),
            ascii(0x0131, "KonomiTV"),
            ascii(0x0132, time),
            Entry(tag: 0x0213, type: 3, count: 1, data: be16(1)),
            Entry(tag: 0x8769, type: 4, count: 1, data: be32(0)),
            Entry(tag: 0x9C9C, type: 1, count: comment.count, data: comment),
        ]
        let exif: [Entry] = [
            Entry(tag: 0x9000, type: 7, count: 4, data: Array("0230".utf8)),
            ascii(0x9003, time),
            ascii(0x9004, time),
            Entry(tag: 0x9101, type: 7, count: 4, data: [1, 2, 3, 0]),
            Entry(tag: 0xA000, type: 7, count: 4, data: Array("0100".utf8)),
            Entry(tag: 0xA001, type: 3, count: 1, data: be16(1)),
        ]
        let exifOffset = 8 + size(zeroth)
        zeroth[6].data = be32(exifOffset)
        return Data([0x4D, 0x4D, 0x00, 0x2A] + be32(8) + ifd(zeroth, at: 8) + ifd(exif, at: exifOffset))
    }

    private static func size(_ e: [Entry]) -> Int {
        2 + e.count * 12 + 4 + e.reduce(0) { $0 + ($1.data.count > 4 ? $1.data.count + $1.data.count % 2 : 0) }
    }

    private static func ifd(_ entries: [Entry], at offset: Int) -> [UInt8] {
        var head = be16(entries.count), tail: [UInt8] = []
        let tailOffset = offset + 2 + entries.count * 12 + 4
        for e in entries {
            head += be16(Int(e.tag)) + be16(Int(e.type)) + be32(e.count)
            if e.data.count <= 4 {
                head += e.data + [UInt8](repeating: 0, count: 4 - e.data.count)
            } else {
                head += be32(tailOffset + tail.count)
                tail += e.data
                if tail.count % 2 == 1 { tail.append(0) }
            }
        }
        return head + be32(0) + tail
    }
}

/// キャプチャのファイル名 (TVTest と同じマクロ)。
public struct CaptureFilename: Sendable {
    public var channelName: String
    public var serviceID: Int
    public var remoconID: Int
    public var title: String
    public var eventID: Int
    public var start: Date
    public var end: Date

    public init(channelName: String, serviceID: Int, remoconID: Int, title: String, eventID: Int, start: Date, end: Date) {
        self.channelName = channelName
        self.serviceID = serviceID
        self.remoconID = remoconID
        self.title = title
        self.eventID = eventID
        self.start = start
        self.end = end
    }

    /// 設定画面の見本。
    public static let sample = CaptureFilename(
        channelName: "NHK総合", serviceID: 1024, remoconID: 1, title: "[二][字]今日のニュース", eventID: 65535,
        start: Date(timeIntervalSince1970: 1_711_940_400), end: Date(timeIntervalSince1970: 1_711_941_300))

    public static let macros: [(name: String, label: String)] = [
        ("%date%", "現在日付 (YYYYMMDD)"), ("%time%", "現在時刻 (HHMMSS)"),
        ("%year%", "年 (4 桁)"), ("%year2%", "年 (2 桁)"), ("%month%", "月"), ("%month2%", "月 (2 桁)"),
        ("%day%", "日"), ("%day2%", "日 (2 桁)"), ("%hour%", "時"), ("%hour2%", "時 (2 桁)"),
        ("%minute%", "分"), ("%minute2%", "分 (2 桁)"), ("%second%", "秒"), ("%second2%", "秒 (2 桁)"),
        ("%day-of-week%", "曜日"), ("%start-date%", "番組の開始日付"), ("%start-time%", "番組の開始時刻"),
        ("%end-date%", "番組の終了日付"), ("%end-time%", "番組の終了時刻"),
        ("%event-duration-hour%", "番組の長さの時間"), ("%event-duration-min%", "番組の長さの分"),
        ("%event-duration-sec%", "番組の長さの秒"),
        ("%channel-name%", "チャンネル名"), ("%channel-no%", "リモコン番号"), ("%channel-no2%", "リモコン番号 (2 桁)"),
        ("%channel-no3%", "リモコン番号 (3 桁)"), ("%event-name%", "番組名"), ("%event-id%", "イベント ID"),
        ("%service-name%", "サービス名"), ("%service-id%", "サービス ID"),
    ]

    public func string(pattern: String, now: Date = .now) -> String {
        var values: [String: String] = [
            "channel-name": channelName, "service-name": channelName, "service-id": "\(serviceID)",
            "channel-no": "\(remoconID)", "channel-no2": Self.pad(remoconID, 2), "channel-no3": Self.pad(remoconID, 3),
            "event-name": title, "event-id": "\(eventID)",
        ]
        for (prefix, date) in [("", now), ("start-", start), ("end-", end)] {
            for (name, format) in [("date", "yyyyMMdd"), ("year", "yyyy"), ("year2", "yy"), ("month", "M"), ("month2", "MM"),
                                   ("day", "d"), ("day2", "dd"), ("time", "HHmmss"), ("hour", "H"), ("hour2", "HH"),
                                   ("minute", "m"), ("minute2", "mm"), ("second", "s"), ("second2", "ss"),
                                   ("day-of-week", "EEE")] {
                values[prefix + name] = Self.format(date, format)
            }
        }
        let sec = max(0, Int(end.timeIntervalSince(start).rounded()))
        for (name, v) in [("hour", sec / 3600), ("min", sec / 60 % 60), ("sec", sec % 60)] {
            values["event-duration-\(name)"] = "\(v)"
            values["event-duration-\(name)2"] = Self.pad(v, 2)
        }
        // 置き換えた中身 (番組名など) に % があっても、もう一度は置き換えない
        var out = "", rest = pattern[...]
        while let a = rest.firstIndex(of: "%") {
            out += rest[..<a]
            let tail = rest[rest.index(after: a)...]
            if let b = tail.firstIndex(of: "%"), let v = values[String(tail[..<b])] {
                out += v
                rest = tail[tail.index(after: b)...]
            } else {
                out += "%"
                rest = tail
            }
        }
        out += rest
        return Self.sanitize(out)
    }

    /// ファイル名に使えない文字を全角に直す。
    static func sanitize(_ s: String) -> String {
        let table: [Character: Character] = ["/": "／", "\\": "＼", ":": "：", "*": "＊", "?": "？", "\"": "”",
                                             "<": "＜", ">": "＞", "|": "｜", "\n": " "]
        let t = String(s.map { table[$0] ?? $0 })
        return t.isEmpty ? "Capture" : t
    }

    private static func pad(_ n: Int, _ width: Int) -> String {
        String(repeating: "0", count: max(0, width - "\(n)".count)) + "\(n)"
    }

    private static func format(_ d: Date, _ f: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: f == "EEE" ? "ja_JP" : "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "Asia/Tokyo")
        df.dateFormat = f
        return df.string(from: d)
    }
}
