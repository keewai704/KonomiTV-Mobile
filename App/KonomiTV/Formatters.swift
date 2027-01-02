import Foundation
import KonomiCore
import Observation

/// 時刻の表し方。設定を変えると、時刻を出している画面が描き直される。
@Observable
final class ClockStyle {
    static let shared = ClockStyle()
    var uses28Hour = false
}

extension Date {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .current

    private static func style(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "ja_JP")
        d.timeZone = tokyo
        d.dateFormat = f
        return d
    }

    private static let mdw = style("M/d(E)")
    private static let ymdw = style("yyyy/M/d(E)")

    /// 28 時間表記では、0〜3 時台を前の日の 24〜27 時台とする。
    private var broadcastClock: (day: Date, hour: Int) {
        ClockStyle.shared.uses28Hour && tokyoHour < 4 ? (addingTimeInterval(-86400), tokyoHour + 24) : (self, tokyoHour)
    }

    private var minuteSecond: (Int, Int) {
        let c = Calendar.tokyo.dateComponents([.minute, .second], from: self)
        return (c.minute ?? 0, c.second ?? 0)
    }

    var hourMinute: String { String(format: "%d:%02d", broadcastClock.hour, minuteSecond.0) }
    var hourMinuteSecond: String { String(format: "%d:%02d:%02d", broadcastClock.hour, minuteSecond.0, minuteSecond.1) }
    var monthDayWeekday: String { Self.mdw.string(from: broadcastClock.day) }
    var shortDateTime: String { "\(monthDayWeekday) \(hourMinute)" }
    var longDateTime: String { "\(Self.ymdw.string(from: broadcastClock.day)) \(hourMinute)" }

    /// 東京時間の時 (0–23)。
    var tokyoHour: Int { Calendar.tokyo.component(.hour, from: self) }
}

extension Calendar {
    static let tokyo: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        c.locale = Locale(identifier: "ja_JP")
        return c
    }()
}

enum Format {
    static func timeRange(_ start: Date, _ end: Date) -> String { "\(start.hourMinute) 〜 \(end.hourMinute)" }

    /// 57分、1時間54分 のような長さ。
    static func duration(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return "\(m)分" }
        return m % 60 == 0 ? "\(m / 60)時間" : "\(m / 60)時間\(m % 60)分"
    }

    /// 再生位置 1:02:03 / 2:03。
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    static func count(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "ja_JP"))) }
}

extension Program {
    var timeRange: String { Format.timeRange(startTime, endTime) }
    var genreMajor: GenreMajor? { genres.first.flatMap { GenreMajor(rawValue: $0.major) } }
}

extension RecordedProgram {
    var channelAndDate: String {
        [channel?.name, startTime.shortDateTime].compactMap { $0 }.joined(separator: "・")
    }
}

extension Channel {
    var numberLabel: String { "Ch \(channelNumber)" }
}
