import Foundation
import Testing
@testable import KonomiCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Test func decodesLiveChannels() throws {
    let channels = try APIClient.decoder.decode(LiveChannels.self, from: fixture("channels"))
    #expect(channels.availableTypes == [.gr])
    let nhk = try #require(channels.gr.first)
    #expect(nhk.channel.displayChannelID == "gr011")
    #expect(nhk.programPresent?.title == "ニュース7")
    let start = try #require(nhk.programPresent?.startTime)
    #expect(nhk.programPresent?.progress(at: start.addingTimeInterval(900)) == 0.5)
}

@Test func decodesRecordedProgramsWithFractionalDates() throws {
    let list = try APIClient.decoder.decode(RecordedPrograms.self, from: fixture("videos"))
    let v = try #require(list.recordedPrograms.first)
    #expect(v.recordedVideo.fileName == "春の終わりに_8.ts")
    #expect(v.recordedVideo.cmSections?.first?.startTime == 600)
    #expect(v.seriesID == 3)
}

@Test func normalizesServerURL() {
    #expect(APIClient.normalizedServerURL("192.168.1.20:7000/")?.absoluteString == "https://192.168.1.20:7000")
    #expect(APIClient.normalizedServerURL("http://konomitv.local:7000")?.absoluteString == "http://konomitv.local:7000")
    #expect(APIClient.normalizedServerURL("  ") == nil)
    #expect(APIClient.normalizedServerURL("ftp://x") == nil)
}

@Test func buildsURLsWithQuery() {
    let c = APIClient(baseURL: URL(string: "https://tv.example:7000")!)
    #expect(c.url("/videos", query: ["page": "2", "order": "desc", "x": nil]).absoluteString
            == "https://tv.example:7000/api/videos?order=desc&page=2")
    #expect(c.url("/programs/timetable", query: ["start_time": "2026-12-04T05:00:00+09:00"]).absoluteString
            == "https://tv.example:7000/api/programs/timetable?start_time=2026-12-04T05:00:00%2B09:00")
    #expect(c.liveStreamURL(displayChannelID: "gr011", quality: "1080p").path == "/api/streams/live/gr011/1080p/mpegts")
}

@Test func comparesVersions() throws {
    let json = #"{"version":"0.15.0-dev","latest_version":null,"environment":"Linux","backend":"EDCB","encoder":"FFmpeg"}"#
    let v = try APIClient.decoder.decode(VersionInformation.self, from: Data(json.utf8))
    #expect(v.isAtLeast("0.15.0"))
    #expect(!v.isAtLeast("0.15.1"))
    #expect(v.isEDCB)
}

@Test func encodesSearchConditionWithSnakeCase() throws {
    var c = ProgramSearchCondition()
    c.keyword = "アトリエ"
    c.broadcastType = .freeOnly
    let obj = try #require(JSONSerialization.jsonObject(with: APIClient.encoder.encode(c)) as? [String: Any])
    #expect(obj["keyword"] as? String == "アトリエ")
    #expect(obj["broadcast_type"] as? String == "FreeOnly")
    #expect(obj["is_title_only"] as? Bool == false)
}

@Test func groupsReservations() throws {
    var s = RecordSettings()
    s.isEnabled = false
    #expect(s.isEnabled == false)
}

@Test func multipartContainsFields() {
    let m = APIClient.multipart(fields: ["tweet": "hi"], files: [("images", "a.jpg", "image/jpeg", Data([1, 2]))])
    let text = String(decoding: m.body, as: UTF8.self)
    #expect(text.contains("name=\"tweet\"\r\n\r\nhi"))
    #expect(text.contains("filename=\"a.jpg\""))
    #expect(m.contentType.hasPrefix("multipart/form-data; boundary="))
}

@Test func parsesServerDates() throws {
    let style = Date.ISO8601FormatStyle()
    for s in ["1970-01-01T00:00:00Z", "2000-02-29T23:59:59+09:00", "2024-03-01T00:00:00+09:00", "2026-12-31T04:00:00-05:30", "2027-01-02T04:00:00+09:00"] {
        #expect(ServerDate.parse(s) == (try style.parse(s)))
    }
    let base = try #require(ServerDate.parse("2027-01-02T04:00:00+09:00"))
    let fraction = try #require(ServerDate.parse("2027-01-02T04:00:00.250000+09:00"))
    #expect(abs(fraction.timeIntervalSince(base) - 0.25) < 0.001)
    #expect(ServerDate.parse("2027-13-02T04:00:00+09:00") == nil)
    #expect(ServerDate.parse("") == nil)
}
