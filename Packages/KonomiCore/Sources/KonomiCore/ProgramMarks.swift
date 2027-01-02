import Foundation

/// 番組名に付く [字] や [デ] のような放送の記号。一覧では外して番組名を読みやすくし、詳細では意味の分かる言葉で出す。
public enum ProgramMarks {
    /// 受信の仕方を示す記号だけを扱う。[新][終][再][初][生] は番組を選ぶ手がかりになるので、番組名に残す。
    private static let labels: [String: String] = [
        "字": "字幕", "デ": "データ放送", "二": "二か国語", "多": "音声多重", "解": "解説放送", "双": "双方向", "手": "手話",
        "吹": "吹き替え", "SS": "サラウンド", "S": "ステレオ", "HV": "ハイビジョン", "W": "ワイド",
    ]

    public static func split(_ title: String) -> (title: String, marks: [String]) {
        var out = "", marks: [String] = []
        var rest = title[...]
        while let open = rest.firstIndex(of: "[") {
            out += rest[..<open]
            let inner = rest.index(after: open)
            if let close = rest[inner...].firstIndex(of: "]"), let label = labels[String(rest[inner..<close])] {
                if !marks.contains(label) { marks.append(label) }
                rest = rest[rest.index(after: close)...]
            } else {
                out += "["
                rest = rest[inner...]
            }
        }
        out += rest
        let clean = out.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? (title, []) : (clean, marks)
    }
}

extension String {
    /// 放送の記号を外した番組名。
    public var withoutProgramMarks: String { ProgramMarks.split(self).title }
}
