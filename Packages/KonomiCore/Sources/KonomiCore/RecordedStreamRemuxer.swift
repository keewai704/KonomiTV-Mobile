import Foundation

/// 録画番組の HLS の区切り (MPEG-TS) を、libVLC で正しく再生できる並びに直す。
///
/// サーバーが返す区切りには、そのままでは困る点が 3 つある。
/// - 時刻の基準 (PCR) がない。libVLC は音声の時刻で代用する。
/// - 映像のエンコードの立ち上がりが遅いと、音声だけが何十秒分も先に詰め込まれ、あとの区切りには音声が入らない。
///   代用した基準も先へ飛ぶので、シークの後に映像が止まり、時刻もずれる。
/// - 字幕と文字スーパーが ID3 (aribb24.js 用) に入っていて、libVLC では読めない。
///
/// そこで、音声と字幕を映像の時刻に合わせて区切りに割り振り直し、PCR を付け、字幕を放送と同じ形式に戻す。
public struct RecordedStreamRemuxer: Sendable {
    /// PES 1 つ分の TS パケット。
    private struct Unit: Sendable {
        var pid: Int
        /// DTS (90 kHz)。最初の映像からの差。
        var time: Int64
        var packets: [UInt8]
        var sent = false
    }

    private static let packet = 188
    private static let wrap: Int64 = 1 << 33
    private static let second: Int64 = 90_000
    private static let captionPID = 0x1C0
    private static let superimposePID = 0x1C1

    private var origin: Int64?
    /// 先に届いた音声と字幕。区切りをまたいで使うので取っておく。
    private var pool: [Unit] = []
    private var counters: [Int: UInt8] = [:]
    private var lastSequence: Int?
    private var lastPCR = Int64.min
    private var hasCaptions = false
    private var hasSuperimpose = false

    public init() {}

    /// 区切りを 1 つ直す。映像のない区切りなど、扱えないものはそのまま返す。
    public mutating func remux(_ data: Data, sequence: Int) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.packet, bytes[0] == 0x47 else { return data }
        var tables: [[UInt8]] = []
        var seenTables: Set<Int> = []
        var units: [Unit] = []
        var open: [Int: Int] = [:]
        var videoPID: Int?

        var at = 0
        while at + Self.packet <= bytes.count, bytes[at] == 0x47 {
            defer { at += Self.packet }
            let pid = Int(bytes[at + 1] & 0x1F) << 8 | Int(bytes[at + 2])
            let starts = bytes[at + 1] & 0x40 != 0
            let control = bytes[at + 3] >> 4 & 3
            let body = at + 4 + (control & 2 != 0 ? 1 + Int(bytes[at + 4]) : 0)
            let packet = bytes[at..<(at + Self.packet)]
            if starts, control & 1 != 0, body + 14 <= at + Self.packet, bytes[body] == 0, bytes[body + 1] == 0, bytes[body + 2] == 1 {
                if videoPID == nil, bytes[body + 3] & 0xF0 == 0xE0 { videoPID = pid }
                let flags = bytes[body + 7] >> 6
                if flags == 2 || flags == 3 && body + 19 <= at + Self.packet {
                    let raw = Self.timestamp(bytes, at: body + (flags == 3 ? 14 : 9))
                    if origin == nil, pid == videoPID { origin = raw }
                    open[pid] = units.count
                    units.append(Unit(pid: pid, time: raw, packets: Array(packet)))
                    continue
                }
            }
            if let i = open[pid] {
                units[i].packets += packet
            } else if starts, pid != 0x1FFF, seenTables.insert(pid).inserted {
                tables.append(Array(packet))
            }
        }
        // 映像より前に音声が並ぶので、差を取るのは映像を見つけたあと
        guard let videoPID, let origin else { return data }
        for i in units.indices { units[i].time = Self.difference(units[i].time, origin) }

        let video = units.filter { $0.pid == videoPID }
        guard let first = video.map(\.time).min(), let last = video.map(\.time).max() else { return data }
        let end = last + max(1, (last - first) / Int64(max(1, video.count - 1)))

        var others: [Unit] = []
        for u in units where u.pid != videoPID {
            let captions = Self.captions(in: u.packets)
            if let captions {
                for c in captions {
                    // 文字スーパーも字幕として読ませる (libVLC は字幕の識別子しか受け付けない)
                    let superimpose = c[0] == 0x81
                    if superimpose { hasSuperimpose = true } else { hasCaptions = true }
                    let pid = superimpose ? Self.superimposePID : Self.captionPID
                    others.append(Unit(pid: pid, time: u.time, packets: Self.packetize([0x80] + c.dropFirst(), pid: pid,
                                                                                       pts: Self.wrapped(u.time + origin))))
                }
            } else {
                others.append(u)
            }
        }

        // 同じ範囲を受け取り直したときは新しいほうを使う
        var ranges: [Int: ClosedRange<Int64>] = [:]
        for u in others {
            let r = ranges[u.pid]
            ranges[u.pid] = min(r?.lowerBound ?? u.time, u.time)...max(r?.upperBound ?? u.time, u.time)
        }
        pool.removeAll { ranges[$0.pid]?.contains($0.time) == true || $0.time < first - 300 * Self.second }
        pool += others

        let continues = lastSequence.map { $0 + 1 == sequence } ?? false
        var output = video
        for i in pool.indices where pool[i].time < end {
            let wanted = continues ? !pool[i].sent && pool[i].time > first - 3 * Self.second : pool[i].time >= first - Self.second / 20
            if wanted { output.append(pool[i]) }
            pool[i].sent = true
        }
        // 並べ替えは元の順を保たないので、同じ時刻どうしの順も決めておく
        let order = output.indices.sorted {
            let a = output[$0], b = output[$1]
            return a.time != b.time ? a.time < b.time : $0 < $1
        }
        if !continues { lastPCR = .min }
        lastSequence = sequence

        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + bytes.count / 16)
        for t in tables { result += stamped(Self.isProgramMap(t) ? programMap(t) : t, pid: Self.pid(t)) }
        var clockAt = Int64.min
        for i in order {
            let u = output[i]
            if clockAt == .min || u.time - clockAt >= Self.second / 20 {
                clockAt = u.time
                lastPCR = max(u.time - Self.second * 3 / 10, lastPCR)
                result += clock(Self.wrapped(lastPCR + origin), pid: videoPID)
            }
            result += stamped(u.packets, pid: u.pid)
        }
        return Data(result)
    }

    // MARK: - TS

    private static func pid(_ p: [UInt8]) -> Int { Int(p[1] & 0x1F) << 8 | Int(p[2]) }

    /// 並べ替えたので、連続性の番号を振り直す。
    private mutating func stamped(_ packets: [UInt8], pid: Int) -> [UInt8] {
        var p = packets
        var at = 0
        var n = counters[pid] ?? 0
        while at < p.count {
            if p[at + 3] & 0x10 != 0 {
                p[at + 3] = p[at + 3] & 0xF0 | n
                n = (n + 1) & 0x0F
            } else {
                p[at + 3] = p[at + 3] & 0xF0 | (n &- 1) & 0x0F
            }
            at += Self.packet
        }
        counters[pid] = n
        return p
    }

    /// PCR だけを運ぶパケット。
    private func clock(_ value: Int64, pid: Int) -> [UInt8] {
        var p = [UInt8](repeating: 0xFF, count: Self.packet)
        p[0] = 0x47
        p[1] = UInt8(pid >> 8 & 0x1F)
        p[2] = UInt8(pid & 0xFF)
        p[3] = 0x20 | ((counters[pid] ?? 0) &- 1) & 0x0F
        p[4] = UInt8(Self.packet - 5)
        p[5] = 0x10
        for i in 0..<4 { p[6 + i] = UInt8(truncatingIfNeeded: value >> Int64(25 - 8 * i)) }
        p[10] = UInt8(value & 1) << 7 | 0x7E
        p[11] = 0
        return p
    }

    static func timestamp(_ b: [UInt8], at i: Int) -> Int64 {
        let high = Int64(b[i] >> 1 & 7) << 30
        let middle = Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15
        let low = Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
        return high | middle | low
    }

    private static func wrapped(_ t: Int64) -> Int64 { t & (wrap - 1) }

    /// 33 ビットの折り返しをまたいでも正しい差。
    private static func difference(_ a: Int64, _ b: Int64) -> Int64 {
        let d = (a - b) & (wrap - 1)
        return d >= wrap / 2 ? d - wrap : d
    }

    private static func packetize(_ data: [UInt8], pid: Int, pts: Int64) -> [UInt8] {
        let length = data.count + 8
        var pes: [UInt8] = [0, 0, 1, 0xBD]
        pes.append(UInt8(length >> 8 & 0xFF))
        pes.append(UInt8(length & 0xFF))
        pes += [0x84, 0x80, 5]
        pes.append(0x21 | UInt8(pts >> 30 & 7) << 1)
        pes.append(UInt8(pts >> 22 & 0xFF))
        pes.append(UInt8(pts >> 15 & 0x7F) << 1 | 1)
        pes.append(UInt8(pts >> 7 & 0xFF))
        pes.append(UInt8(pts & 0x7F) << 1 | 1)
        pes += data
        var out: [UInt8] = []
        var at = 0
        while at < pes.count {
            let n = min(Self.packet - 4, pes.count - at)
            let padding = Self.packet - 4 - n
            let start: UInt8 = at == 0 ? 0x40 : 0
            out.append(0x47)
            out.append(start | UInt8(pid >> 8))
            out.append(UInt8(pid & 0xFF))
            out.append(padding > 0 ? 0x30 : 0x10)
            if padding > 0 { out.append(UInt8(padding - 1)) }
            if padding > 1 { out.append(0) }
            if padding > 2 { out += [UInt8](repeating: 0xFF, count: padding - 2) }
            out += pes[at..<(at + n)]
            at += n
        }
        return out
    }

    // MARK: - 字幕

    /// ID3 に包まれた字幕を取り出す。ID3 でなければ nil。
    private static func captions(in packets: [UInt8]) -> [[UInt8]]? {
        var pes: [UInt8] = []
        var at = 0
        while at < packets.count {
            let control = packets[at + 3] >> 4 & 3
            let body = at + 4 + (control & 2 != 0 ? 1 + Int(packets[at + 4]) : 0)
            if control & 1 != 0, body < at + packet { pes += packets[body..<(at + packet)] }
            // 音声は最初のパケットだけで ID3 でないとわかる
            if at == 0 {
                guard pes.count > 9, pes[3] == 0xBD else { return nil }
                let start = 9 + Int(pes[8])
                guard pes.count > start + 10, pes[start..<(start + 3)].elementsEqual("ID3".utf8) else { return nil }
            }
            at += packet
        }
        let id3 = Array(pes[(9 + Int(pes[8]))...])
        func size(_ i: Int) -> Int { id3[i..<(i + 4)].reduce(0) { $0 << 7 | Int($1 & 0x7F) } }
        let owner = Array("aribb24.js\0".utf8)
        let end = min(id3.count, 10 + size(6))
        var found: [[UInt8]] = []
        var i = 10
        while i + 10 <= end {
            let n = size(i + 4), body = i + 10
            guard n > 0, body + n <= end else { break }
            if id3[i..<(i + 4)].elementsEqual("PRIV".utf8), n > owner.count, id3[body..<(body + owner.count)].elementsEqual(owner) {
                found.append(Array(id3[(body + owner.count)..<(body + n)]))
            }
            i = body + n
        }
        return found
    }

    private static func isProgramMap(_ p: [UInt8]) -> Bool { p[3] & 0x30 == 0x10 && p[4] == 0 && p[5] == 2 }

    /// 番組の構成の表 (PMT) で、ID3 の代わりに字幕と文字スーパーを名乗る。
    private func programMap(_ p: [UInt8]) -> [UInt8] {
        let length = 3 + (Int(p[6] & 0x0F) << 8 | Int(p[7]))
        guard length > 16, 5 + length <= Self.packet else { return p }
        let section = Array(p[5..<(5 + length)])
        var at = 12 + (Int(section[10] & 0x0F) << 8 | Int(section[11]))
        guard at <= length - 4 else { return p }
        var out = Array(section[..<at])
        while at + 5 <= length - 4 {
            let n = 5 + (Int(section[at + 3] & 0x0F) << 8 | Int(section[at + 4]))
            guard at + n <= length - 4 else { return p }
            if section[at] != 0x15 { out += section[at..<(at + n)] }
            at += n
        }
        // ストリーム識別 (0x30, 0x31 は字幕) と、データ符号化方式 (0x0008 は字幕)
        func entry(_ pid: Int, _ tag: UInt8) -> [UInt8] {
            let head: [UInt8] = [0x06, 0xE0 | UInt8(pid >> 8), UInt8(pid & 0xFF), 0xF0, 8]
            return head + [0x52, 1, tag, 0xFD, 3, 0x00, 0x08, 0x3D]
        }
        if hasCaptions { out += entry(Self.captionPID, 0x30) }
        if hasSuperimpose { out += entry(Self.superimposePID, 0x31) }
        guard out.count + 4 <= Self.packet - 5 else { return p }
        out[1] = out[1] & 0xF0 | UInt8((out.count + 1) >> 8)
        out[2] = UInt8((out.count + 1) & 0xFF)
        let version: UInt8 = (hasCaptions ? 1 : 0) + (hasSuperimpose ? 2 : 0)
        out[5] = out[5] & 0xC1 | version << 1
        let crc = Self.crc32(out)
        out += (0..<4).map { UInt8(crc >> UInt32(24 - 8 * $0) & 0xFF) }
        return Array(p[..<5]) + out + [UInt8](repeating: 0xFF, count: Self.packet - 5 - out.count)
    }

    static func crc32(_ b: [UInt8]) -> UInt32 {
        b.reduce(0xFFFF_FFFF) { crc, x in
            (0..<8).reduce(crc ^ UInt32(x) << 24) { c, _ in c & 0x8000_0000 != 0 ? c << 1 ^ 0x04C1_1DB7 : c << 1 }
        }
    }
}
