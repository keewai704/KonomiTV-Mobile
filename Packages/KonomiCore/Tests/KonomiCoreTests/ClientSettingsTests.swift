import Foundation
import Testing
@testable import KonomiCore

struct ClientSettingsTests {
    @Test func roundTripsEveryKey() throws {
        var s = ClientSettings()
        s.mylist = [MyListItem(type: .series, id: 3, createdAt: 10), MyListItem(type: .video, id: 4, createdAt: 11.5)]
        s.commentSpeedRate = 1.5
        s.watermarkPosition = .topRight
        let d = SettingsSync.dictionary(s)
        #expect(Set(d.keys) == Set(ClientSettings.CodingKeys.allCases.map(\.rawValue)))
        #expect(SettingsSync.settings(d) == s)
        #expect(d["mylist"] == .array([
            .object(["type": .string("Series"), "id": .number(3), "created_at": .number(10)]),
            .object(["type": .string("RecordedProgram"), "id": .number(4), "created_at": .number(11.5)]),
        ]))
    }

    @Test func keepsDefaultsForUnreadableKeys() throws {
        let json = #"{"tweet_hashtag_position":"Nowhere","comment_font_size":20,"mylist":[{"id":1,"created_at":"2024-01-01T00:00:00Z"}]}"#
        let s = try JSONDecoder().decode(ClientSettings.self, from: Data(json.utf8))
        #expect(s.hashtagPosition == .append && s.commentFontSize == 20)
        #expect(s.mylist == [MyListItem(type: .video, id: 1, createdAt: 1_704_067_200)])
    }

    @Test func mergeKeepsBothSides() {
        let base: [String: JSONValue] = ["a": .number(1), "b": .number(1)]
        let merged = SettingsSync.merge(base: base, local: ["a": .number(2), "b": .number(1)],
                                        server: ["a": .number(1), "b": .number(3), "unknown": .bool(true)])
        #expect(merged == ["a": .number(2), "b": .number(3), "unknown": .bool(true)])
    }

    @Test func decidesReplyThread() {
        let now = Date(timeIntervalSince1970: 1_711_940_400)
        var state = ReplyThread.State(startedAt: now, hashtagKey: "a,b")
        state.lastID = "1"
        #expect(ReplyThread.hashtagKey(["#B", "#a"]) == "a,b")
        #expect(ReplyThread.decide(mode: .disabled, state: state, hashtagKey: "a,b", now: now) == .standalone)
        #expect(ReplyThread.decide(mode: .perHashtag, state: state, hashtagKey: "a,b", now: now) == .reply)
        #expect(ReplyThread.decide(mode: .perHashtag, state: state, hashtagKey: "c", now: now) == .startThread)
        #expect(ReplyThread.decide(mode: .perHashtag, state: state, hashtagKey: "", now: now) == .standaloneAndClear)
        #expect(ReplyThread.decide(mode: .perDay, state: state, hashtagKey: "", now: now + 86400) == .startThread)
        #expect(ReplyThread.decide(mode: .perDay, state: nil, hashtagKey: "", now: now) == .startThread)
    }

    @Test func composesTweets() {
        let tags = TweetText.normalizeHashtags("＃nhk　tv", channelHashtag: "#nhk")
        #expect(tags == ["#nhk", "#tv"])
        #expect(TweetText.compose("本文", hashtags: tags, position: .appendWithLineBreak) == "本文\n#nhk #tv")
        #expect(TweetText.compose("", hashtags: tags, position: .prepend) == "#nhk #tv")
        #expect(TweetText.remaining("本文", hashtags: tags) == 140 - 8 - 2)
    }

    @Test func buildsFilenames() {
        let s = CaptureFilename.sample.string(pattern: "%event-name%_%start-date%-%start-time%_%channel-no2%_%unknown%_100%",
                                              now: Date(timeIntervalSince1970: 0))
        #expect(s == "[二][字]今日のニュース_20240401-120000_01_%unknown%_100%")
        #expect(CaptureFilename.sanitize("a/b:c") == "a／b：c")
    }

    @Test func insertsExif() throws {
        var m = CaptureMetadata(capturedAt: Date(timeIntervalSince1970: 1_711_940_400), position: 12.5, networkID: 32736, serviceID: 1024,
                                eventID: 5, title: "番組", description: "", startTime: Date(timeIntervalSince1970: 1_711_940_400),
                                endTime: nil, duration: nil)
        m.captionText = "字幕"
        // SOI, 空の APP0, DQT
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xDB, 0, 2])
        let out = [UInt8](try CaptureExif.insert(m, into: jpeg))
        #expect(Array(out.prefix(4)) == [0xFF, 0xD8, 0xFF, 0xE1])
        let size = Int(out[4]) << 8 | Int(out[5])
        #expect(Array(out[(4 + size)...]) == [0xFF, 0xDB, 0, 2])
        // 0th IFD の 8 番目 (XPComment) をたどって JSON を読み戻す
        let tiff = Array(out[12...])
        let e = 8 + 2 + 7 * 12
        func be32(_ i: Int) -> Int { tiff[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) } }
        #expect(Int(tiff[e]) << 8 | Int(tiff[e + 1]) == 0x9C9C)
        let bytes = Array(tiff[be32(e + 8)..<(be32(e + 8) + be32(e + 4))])
        let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(String(decoding: units, as: UTF16.self).utf8)) as? [String: Any])
        #expect(obj["caption_text"] as? String == "字幕")
        #expect(obj["end_time"] is NSNull)
        #expect(obj["event_id"] as? Int == 5)
    }

    @Test func encodesAtURIInPath() {
        let api = APIClient(baseURL: URL(string: "https://example.com/tv")!)
        #expect(api.url(segments: ["bluesky", "at://did:plc:x/app.bsky.feed.post/1", "like"]).absoluteString
            == "https://example.com/tv/api/bluesky/at%3A%2F%2Fdid%3Aplc%3Ax%2Fapp.bsky.feed.post%2F1/like")
        var q = CaptureQuery()
        q.tagIDs = [2, 1]
        #expect(api.url("/captures", items: q.items).query == "tag_ids=1&tag_ids=2")
        #expect(VideoQuality.q720p.path(hevc: true, film: true) == "720p-hevc-24fps")
        #expect(VideoQuality.q1080p60.path(hevc: false, film: true) == "1080p-60fps")
    }

    @Test func genreTableMatchesMajors() {
        #expect(GenreTable.all.count == GenreMajor.allCases.count)
    }
}
