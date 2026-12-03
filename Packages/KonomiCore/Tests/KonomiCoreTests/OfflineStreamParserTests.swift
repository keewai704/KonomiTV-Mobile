import Foundation
import Testing
@testable import KonomiCore

struct OfflineStreamParserTests {
    private func u32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }

    private func stream(segments: [Data], count: UInt32? = nil) -> Data {
        let meta = Data(#"{"video_id":7,"file_hash":"abc","quality":"720p","duration_seconds":12.5}"#.utf8)
        var d = Data("KTVODLP\n".utf8) + u32(UInt32(meta.count)) + meta
        for (i, s) in segments.enumerated() { d += u32(UInt32(i)) + u32(6000) + u32(UInt32(s.count)) + s }
        return d + u32(0xFFFF_FFFF) + u32(count ?? UInt32(segments.count))
    }

    @Test func parsesAcrossArbitraryChunks() throws {
        let segs = [Data(repeating: 1, count: 1000), Data(repeating: 2, count: 333)]
        let all = stream(segments: segs)
        for size in [1, 7, 64, all.count] {
            var p = OfflineStreamParser()
            var events: [OfflineStreamParser.Event] = []
            var i = 0
            while i < all.count {
                events += try p.feed(all.subdata(in: i..<min(i + size, all.count)))
                i += size
            }
            #expect(p.isFinished)
            #expect(events.count == 4)
            guard case .metadata(let m) = events[0] else { Issue.record("no metadata"); return }
            #expect(m.videoID == 7 && m.quality == "720p")
            #expect(events[2] == .segment(index: 1, duration: 6, data: segs[1]))
            #expect(events[3] == .end(segmentCount: 2))
        }
    }

    @Test func detectsTruncation() {
        var p = OfflineStreamParser()
        #expect(throws: OfflineStreamParser.ParseError.truncated(expected: 3, received: 1)) {
            _ = try p.feed(stream(segments: [Data([0])], count: 3))
        }
    }

    @Test func rejectsBadMagic() {
        var p = OfflineStreamParser()
        #expect(throws: OfflineStreamParser.ParseError.badMagic) { _ = try p.feed(Data("HTTP/1.1\n".utf8)) }
    }

    @Test func buildsPlaylist() {
        let s = OfflineStreamParser.playlist(segments: [("0.ts", 6), ("1.ts", 4.5)])
        #expect(s.contains("#EXT-X-TARGETDURATION:6"))
        #expect(s.contains("#EXTINF:4.500,\n1.ts"))
        #expect(s.hasSuffix("#EXT-X-ENDLIST\n"))
    }
}
