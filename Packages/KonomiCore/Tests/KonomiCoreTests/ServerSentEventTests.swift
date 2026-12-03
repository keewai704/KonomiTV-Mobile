import Testing
@testable import KonomiCore

struct ServerSentEventTests {
    @Test func parsesSplitEvents() {
        var p = ServerSentEventParser()
        var events = p.feed("event: initial_log_update\nda")
        events += p.feed("ta: [\"a\",\"b\"]\n\n: comment\ndata: x\ndata: y\n\n")
        #expect(events == [
            .init(event: "initial_log_update", data: #"["a","b"]"#),
            .init(event: "message", data: "x\ny"),
        ])
    }
}
