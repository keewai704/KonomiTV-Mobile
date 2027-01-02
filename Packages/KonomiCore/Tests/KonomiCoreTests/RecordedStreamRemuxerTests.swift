import Foundation
import Testing
@testable import KonomiCore

struct RecordedStreamRemuxerTests {
    private static let video = 0x100, audio = 0x101, id3 = 0x103, map = 0x1000

    /// 1 つの PES を TS パケットにする。
    private func pes(_ pid: Int, stream: UInt8, time: Int64, payload: [UInt8]) -> [UInt8] {
        let t = time & (1 << 33 - 1)
        var d: [UInt8] = [0, 0, 1, stream, 0, 0, 0x80, 0x80, 5]
        d.append(0x21 | UInt8(t >> 30 & 7) << 1)
        d.append(UInt8(t >> 22 & 0xFF))
        d.append(UInt8(t >> 15 & 0x7F) << 1 | 1)
        d.append(UInt8(t >> 7 & 0xFF))
        d.append(UInt8(t & 0x7F) << 1 | 1)
        d += payload
        var out: [UInt8] = []
        var at = 0
        while at < d.count {
            let n = min(184, d.count - at), pad = 184 - n
            let start: UInt8 = at == 0 ? 0x40 : 0
            out.append(0x47)
            out.append(start | UInt8(pid >> 8))
            out.append(UInt8(pid & 0xFF))
            out.append(pad > 0 ? 0x30 : 0x10)
            if pad > 0 { out.append(UInt8(pad - 1)) }
            if pad > 1 { out.append(0) }
            if pad > 2 { out += [UInt8](repeating: 0xFF, count: pad - 2) }
            out += d[at..<(at + n)]
            at += n
        }
        return out
    }

    private func table(_ pid: Int, _ section: [UInt8]) -> [UInt8] {
        let crc = RecordedStreamRemuxer.crc32(section)
        let tail: [UInt8] = (0..<4).map { UInt8(crc >> UInt32(24 - 8 * $0) & 0xFF) }
        let s: [UInt8] = section + tail
        let head: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xFF), 0x10, 0]
        return head + s + [UInt8](repeating: 0xFF, count: 183 - s.count)
    }

    private var tables: [UInt8] {
        let pat: [UInt8] = [0, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xF0, 0]
        let pmt: [UInt8] = [2, 0xB0, 28, 0, 1, 0xC1, 0, 0, 0xE1, 0, 0xF0, 0,
                            0x1B, 0xE1, 0, 0xF0, 0, 0x0F, 0xE1, 1, 0xF0, 0, 0x15, 0xE1, 3, 0xF0, 0]
        return table(0, pat) + table(Self.map, pmt)
    }

    private func caption(_ identifier: UInt8, _ body: [UInt8]) -> [UInt8] {
        var data = Array("aribb24.js\0".utf8)
        data.append(identifier)
        data += body
        func size(_ n: Int) -> [UInt8] { [UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F)] }
        var out = Array("ID3".utf8)
        out += [4, 0, 0]
        out += size(data.count + 10)
        out += Array("PRIV".utf8)
        out += size(data.count)
        out += [0, 0]
        out += data
        return out
    }

    private struct Parsed {
        var units: [(pid: Int, time: Int64, payload: [UInt8])] = []
        var clocks: [(index: Int, value: Int64)] = []
        var map: [UInt8] = []
        var continuous = true
    }

    private func parse(_ data: Data) -> Parsed {
        let b = [UInt8](data)
        var r = Parsed()
        var counters: [Int: UInt8] = [:]
        #expect(b.count % 188 == 0)
        for at in stride(from: 0, to: b.count, by: 188) {
            #expect(b[at] == 0x47)
            let pid = Int(b[at + 1] & 0x1F) << 8 | Int(b[at + 2])
            let n = b[at + 3] & 0x0F
            if b[at + 3] & 0x10 == 0 {
                let high = (0..<4).reduce(Int64(0)) { $0 << 8 | Int64(b[at + 6 + $1]) }
                let v = high << 1 | Int64(b[at + 10] >> 7)
                r.clocks.append((r.units.count, v))
                continue
            }
            if let c = counters[pid], (c + 1) & 0x0F != n { r.continuous = false }
            counters[pid] = n
            if pid == Self.map { r.map = Array(b[(at + 5)..<(at + 188)]) }
            guard pid != 0, pid != Self.map else { continue }
            let body = at + 4 + (b[at + 3] & 0x20 != 0 ? 1 + Int(b[at + 4]) : 0)
            if b[at + 1] & 0x40 != 0 {
                r.units.append((pid, RecordedStreamRemuxer.timestamp(b, at: body + 9), Array(b[(body + 14)..<(at + 188)])))
            } else if let i = r.units.lastIndex(where: { $0.pid == pid }) {
                r.units[i].payload += b[body..<(at + 188)]
            }
        }
        return r
    }

    private func frames(_ range: Range<Int64>, from base: Int64) -> [UInt8] {
        range.flatMap { pes(Self.video, stream: 0xE0, time: base + $0 * 3000, payload: [UInt8](repeating: 7, count: 400)) }
    }

    private func sounds(_ range: Range<Int64>, from base: Int64) -> [UInt8] {
        range.flatMap { pes(Self.audio, stream: 0xC0, time: base + $0 * 2000, payload: [UInt8($0 & 0xFF)]) }
    }

    /// 音声が 3 区切り分まとめて先頭に届いても、映像に合わせて割り振る。
    @Test(arguments: [Int64(900_000), (1 << 33) - 100_000])
    func spreadsAudioOverSegments(base: Int64) {
        var m = RecordedStreamRemuxer()
        let length: Int64 = 60  // 2 秒分
        let parts = [
            tables + sounds(0..<270, from: base) + frames(0..<length, from: base),
            tables + frames(length..<(2 * length), from: base),
            tables + frames((2 * length)..<(3 * length), from: base),
        ]
        var previous = Int64.min
        for (i, p) in parts.enumerated() {
            let r = parse(m.remux(Data(p), sequence: 40 + i))
            #expect(r.units.filter { $0.pid == Self.video }.count == 60)
            #expect(r.units.filter { $0.pid == Self.audio }.count == 90)
            #expect(r.continuous)
            #expect(!r.clocks.isEmpty)
            let times = r.units.map { ($0.time - base) & ((1 << 33) - 1) }
            #expect(times == times.sorted())
            for (index, value) in r.clocks {
                let v = (value - base + (1 << 32)) & ((1 << 33) - 1)
                #expect(v >= previous)
                previous = v
                // 基準は、あとに続く映像や音声の時刻より必ず前
                if index < times.count { #expect(v - (1 << 32) < times[index]) }
            }
        }
    }

    @Test func seeksWithinAndOutsideTheAudioAlreadyReceived() {
        var m = RecordedStreamRemuxer()
        _ = m.remux(Data(tables + sounds(0..<900, from: 0) + frames(0..<60, from: 0)), sequence: 0)
        // 受け取り済みの音声がある先へ進む
        let ahead = parse(m.remux(Data(tables + frames(300..<360, from: 0)), sequence: 5))
        #expect(ahead.units.filter { $0.pid == Self.audio }.first.map { $0.time >= 300 * 3000 - 4500 } == true)
        #expect(ahead.units.filter { $0.pid == Self.audio }.count > 85)
        // 同じ区切りを読み直しても、音声が消えない
        let again = parse(m.remux(Data(tables + frames(300..<360, from: 0)), sequence: 5))
        #expect(again.units.count == ahead.units.count)
        // 遠くへ飛んだら、そこで届いた音声だけを使う
        let far = parse(m.remux(Data(tables + sounds(9000..<9090, from: 0) + frames(6000..<6060, from: 0)), sequence: 100))
        #expect(far.units.filter { $0.pid == Self.audio }.count == 90)
    }

    @Test func turnsID3IntoBroadcastCaptions() {
        var m = RecordedStreamRemuxer()
        let long = [UInt8](repeating: 0x21, count: 300)
        let input = tables + pes(Self.id3, stream: 0xBD, time: 6000, payload: caption(0x80, [0xFF, 0xF0] + long))
            + pes(Self.id3, stream: 0xBD, time: 9000, payload: caption(0x81, [0xFF, 0xF0, 1])) + frames(0..<60, from: 0)
        let r = parse(m.remux(Data(input), sequence: 0))
        #expect(!r.units.contains { $0.pid == Self.id3 })
        let c = r.units.filter { $0.pid == 0x1C0 }, s = r.units.filter { $0.pid == 0x1C1 }
        #expect(c.count == 1 && c[0].time == 6000 && c[0].payload == [0x80, 0xFF, 0xF0] + long)
        #expect(s.count == 1 && s[0].time == 9000 && s[0].payload == [0x80, 0xFF, 0xF0, 1])
        // PMT: ID3 が消えて字幕が 2 つ入り、CRC も合う (末尾まで計算すると 0)
        let length = 3 + (Int(r.map[1] & 0x0F) << 8 | Int(r.map[2]))
        #expect(RecordedStreamRemuxer.crc32(Array(r.map[..<length])) == 0)
        #expect(!r.map[12..<length].contains(0x15))
        #expect(length == 12 + 5 + 5 + 13 + 13 + 4)
    }

    @Test func leavesUnknownDataAlone() {
        var m = RecordedStreamRemuxer()
        let text = Data(#"{"detail":"Specified sequence segment was not found"}"#.utf8)
        #expect(m.remux(text, sequence: 0) == text)
        let radio = Data(tables + sounds(0..<30, from: 0))
        #expect(m.remux(radio, sequence: 1) == radio)
    }
}
