import Foundation
import Testing
@testable import KonomiCore

struct CommentTests {
    @Test func parsesCommands() {
        #expect(CommentStyle(mail: "184 red shita big") == CommentStyle(color: "#F02840", position: .bottom, size: .big))
        #expect(CommentStyle(mail: "#123ABC ue") == CommentStyle(color: "#123ABC", position: .top))
        #expect(CommentStyle(mail: nil) == CommentStyle())
    }

    @Test func parsesChatAndControl() {
        let chat = #"{"chat":{"no":5,"date":1700000000,"mail":"184 yellow","user_id":"abc","content":"わこつ"}}"#
        guard case .chat(let c) = JikkyoProtocol.parseComment(chat) else { Issue.record("not chat"); return }
        #expect(c.id == 5 && c.text == "わこつ" && c.style.color == "#FFE133")
        #expect(JikkyoProtocol.parseComment(#"{"ping":{"content":"rf:0"}}"#) == .initialDone)
        #expect(JikkyoProtocol.parseComment(#"{"thread":{"resultcode":1}}"#) == .threadFailed(1))
        #expect(JikkyoProtocol.parseWatch(#"{"type":"seat","data":{"keepIntervalSec":30}}"#) == .seat(keepInterval: 30))
        #expect(JikkyoProtocol.parseWatch(#"{"type":"ping"}"#) == .ping)
    }

    @Test func mutesByKeywordWidthInsensitive() {
        let c = LiveComment(id: 1, text: "ＡＢＣです", userID: "u", date: .now, style: .init())
        var s = ClientSettings()
        #expect(!CommentFilter(s).isMuted(c))
        s.mutedKeywords = [MutedKeyword(match: .partial, pattern: "abc")]
        #expect(CommentFilter(s).isMuted(c))
        s.mutedKeywords = [MutedKeyword(match: .exact, pattern: "abc")]
        #expect(!CommentFilter(s).isMuted(c))
        s.mutedKeywords = [MutedKeyword(match: .regex, pattern: "^Ａ.*す$")]
        #expect(CommentFilter(s).isMuted(c))
        s.mutedKeywords = []
        s.mutedUserIDs = ["u"]
        #expect(CommentFilter(s).isMuted(c))
    }

    @Test func mutesByStyle() {
        func comment(_ text: String, _ style: CommentStyle, premium: Int? = nil) -> LiveComment {
            LiveComment(id: 1, text: text, userID: "u", date: .now, style: style, premium: premium)
        }
        var s = ClientSettings()
        #expect(CommentFilter(s).isMuted(comment("おはよう", .init(size: .big))))
        #expect(CommentFilter(s).isMuted(comment("/nicoad {}", .init(), premium: 3)))
        #expect(!CommentFilter(s).isMuted(comment("おはよう", .init(color: "#F02840", position: .top))))
        s.mutesColored = true
        #expect(CommentFilter(s).isMuted(comment("おはよう", .init(color: "#F02840"))))
        #expect(!CommentFilter(s).isMuted(comment("wwwwwwwwwwww", .init())))
        s.mutesConsecutive = true
        #expect(CommentFilter(s).isMuted(comment("wwwwwwwwwwww", .init())))
        s.mute(comment: "おはよう")
        s.mute(comment: "おはよう")
        #expect(s.mutedKeywords.count == 1)
    }

    @Test func bundledPatternsCompile() {
        for p in [CommentFilterPatterns.vulgar, CommentFilterPatterns.abusive] {
            let d = Data(base64Encoded: p)
            #expect(d != nil)
            #expect((try? NSRegularExpression(pattern: String(decoding: d ?? Data(), as: UTF8.self))) != nil)
        }
    }

    @Test func buildsThreadRequest() throws {
        let s = JikkyoProtocol.threadRequest(threadID: "", threadKey: "nicolive:x")
        let arr = try #require(try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [[String: Any]])
        #expect(arr.count == 5)
        #expect((arr[2]["thread"] as? [String: Any])?["res_from"] as? Int == -100)
    }
}

struct ChannelHashtagTests {
    @Test func prefixMatch() {
        #expect(ChannelHashtag.hashtag(for: "NHK総合1・東京") == "#nhk")
        #expect(ChannelHashtag.hashtag(for: "存在しない局") == nil)
    }
}
