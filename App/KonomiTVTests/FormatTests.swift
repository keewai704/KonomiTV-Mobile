import Testing
@testable import KonomiTV

struct FormatTests {
    @Test func durations() {
        #expect(Format.duration(57 * 60) == "57分")
        #expect(Format.duration(114 * 60) == "1時間54分")
        #expect(Format.clock(3723) == "1:02:03")
    }

    @Test func broadcastDayStartsAtFour() {
        let d = TimetableScreen.broadcastDay(of: .now)
        #expect(d.tokyoHour == 4)
    }
}
