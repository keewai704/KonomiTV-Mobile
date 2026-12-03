import Foundation

/// オフライン保存ストリーム (`KTVODLP` 形式) を分割受信しながら読む。
///
/// 形式: `KTVODLP\n`、メタデータ長 (u32 BE)、JSON、
/// 続いて セグメント番号・長さ (ms)・データ長 (各 u32 BE) とデータの繰り返し、
/// 最後に `0xFFFFFFFF` とセグメント数 (u32 BE)。
public struct OfflineStreamParser: Sendable {
    public struct Metadata: Codable, Sendable, Equatable {
        public var videoID: Int
        public var fileHash: String
        public var quality: String
        public var durationSeconds: Double

        enum CodingKeys: String, CodingKey {
            case videoID = "video_id"
            case fileHash = "file_hash"
            case quality
            case durationSeconds = "duration_seconds"
        }
    }

    public enum Event: Sendable, Equatable {
        case metadata(Metadata)
        case segment(index: Int, duration: Double, data: Data)
        case end(segmentCount: Int)
    }

    public enum ParseError: Error, Equatable {
        case badMagic
        case badMetadata
        case truncated(expected: Int, received: Int)
    }

    private static let magic = Data("KTVODLP\n".utf8)

    private enum State: Sendable { case magic, metadataLength, metadata(Int), segmentHeader, segmentData(Int, Int, Int), done }

    private var buffer = Data()
    private var state: State = .magic
    private var received = 0
    public private(set) var isFinished = false

    public init() {}

    public mutating func feed(_ chunk: Data) throws -> [Event] {
        buffer.append(chunk)
        var events: [Event] = []
        loop: while true {
            switch state {
            case .magic:
                guard buffer.count >= Self.magic.count else { break loop }
                guard buffer.prefix(Self.magic.count) == Self.magic else { throw ParseError.badMagic }
                consume(Self.magic.count)
                state = .metadataLength
            case .metadataLength:
                guard let n = readUInt32(at: 0) else { break loop }
                consume(4)
                state = .metadata(Int(n))
            case .metadata(let n):
                guard buffer.count >= n else { break loop }
                let json = Data(buffer.prefix(n))
                consume(n)
                guard let m = try? JSONDecoder().decode(Metadata.self, from: json) else { throw ParseError.badMetadata }
                events.append(.metadata(m))
                state = .segmentHeader
            case .segmentHeader:
                guard let index = readUInt32(at: 0) else { break loop }
                if index == 0xFFFF_FFFF {
                    guard let count = readUInt32(at: 4) else { break loop }
                    consume(8)
                    guard Int(count) == received else { throw ParseError.truncated(expected: Int(count), received: received) }
                    events.append(.end(segmentCount: Int(count)))
                    isFinished = true
                    state = .done
                } else {
                    guard let ms = readUInt32(at: 4), let len = readUInt32(at: 8) else { break loop }
                    consume(12)
                    state = .segmentData(Int(index), Int(ms), Int(len))
                }
            case .segmentData(let index, let ms, let len):
                guard buffer.count >= len else { break loop }
                let data = Data(buffer.prefix(len))
                consume(len)
                received += 1
                events.append(.segment(index: index, duration: Double(ms) / 1000, data: data))
                state = .segmentHeader
            case .done:
                buffer.removeAll()
                break loop
            }
        }
        return events
    }

    private func readUInt32(at offset: Int) -> UInt32? {
        guard buffer.count >= offset + 4 else { return nil }
        let s = buffer.startIndex + offset
        return buffer[s..<s + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    private mutating func consume(_ n: Int) {
        buffer.removeFirst(n)
        if buffer.isEmpty { buffer = Data() }
    }

    /// 保存したセグメントから再生用の HLS プレイリストを作る。
    public static func playlist(segments: [(name: String, duration: Double)]) -> String {
        let target = Int((segments.map(\.duration).max() ?? 10).rounded(.up))
        var s = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for seg in segments {
            s += "#EXTINF:\(String(format: "%.3f", seg.duration)),\n\(seg.name)\n"
        }
        return s + "#EXT-X-ENDLIST\n"
    }
}
