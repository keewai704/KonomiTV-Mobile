import Testing
@testable import KonomiCore

struct ProgramMarksTests {
    @Test func removesReceptionMarks() {
        let r = ProgramMarks.split("第77回NHK紅白歌合戦 司会は芦田愛菜・堺雅人・二宮和也[多][字][双]")
        #expect(r.title == "第77回NHK紅白歌合戦 司会は芦田愛菜・堺雅人・二宮和也")
        #expect(r.marks == ["音声多重", "字幕", "双方向"])
    }

    @Test func keepsMeaningfulMarks() {
        #expect("[新]火アニバル[字]".withoutProgramMarks == "[新]火アニバル")
        #expect("映画「A」[字][二][デ]◆最新作公開".withoutProgramMarks == "映画「A」◆最新作公開")
    }

    @Test func leavesOtherTitlesAlone() {
        #expect("[字]".withoutProgramMarks == "[字]")
        #expect("番組 [未完".withoutProgramMarks == "番組 [未完")
        #expect("".withoutProgramMarks == "")
    }
}
