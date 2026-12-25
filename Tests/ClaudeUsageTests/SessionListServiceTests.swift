import XCTest
@testable import ClaudeUsage

final class SessionListServiceTests: TranscriptTestCase {
    private func meta(_ id: String, start: String) throws {
        _ = try write(#"{"session_id":"\#(id)","project_path":"/p","start_time":"\#(start)","user_message_count":1,"assistant_message_count":1,"input_tokens":0,"output_tokens":0}"#,
                      to: "usage-data/session-meta/\(id).json")
    }

    private func transcript(_ lines: String..., to name: String) throws {
        _ = try write(lines.joined(separator: "\n") + "\n", to: "projects/-p/\(name).jsonl")
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        for folder in ["usage-data/session-meta", "session-status", "projects/-p/one/subagents/workflows/wf_1", "projects/-p/one/tool-results"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // "two" was forked from "one" and starts with a copy of its call
        try meta("two", start: "2026-12-02T00:00:00.000Z")
        try meta("one", start: "2026-12-01T00:00:00.000Z")
        try transcript(Lines.assistant(id: "a", model: "claude-opus-5-6"), to: "one")
        try transcript(Lines.assistant(id: "a", model: "claude-opus-5-6"), Lines.assistant(id: "b", model: "claude-opus-5-6"), to: "two")
        try transcript(Lines.assistant(id: "s1", model: "claude-sonnet-5-6", output: 500), to: "one/subagents/agent-1")
        try transcript(Lines.assistant(id: "s2", model: "claude-sonnet-5-6", output: 500), to: "one/subagents/workflows/wf_1/agent-2")
        try transcript(Lines.assistant(id: "x"), to: "one/tool-results/not-an-agent")
    }

    private func load() -> [String: SessionInfo] {
        Dictionary(uniqueKeysWithValues: SessionListService(claudeDir: dir.path).loadSessions().map { ($0.sessionId, $0) })
    }

    func testSubagentsCountTowardsTheirSession() throws {
        let one = try XCTUnwrap(load()["one"])
        XCTAssertEqual(one.modelTokens["claude-opus-5-6"]?.input, 10)
        XCTAssertEqual(one.modelTokens["claude-sonnet-5-6"]?.output, 1000, "nested workflow agents count too")
        XCTAssertNil(one.modelTokens["claude-opus-5-5"], "only the subagents folder is read")
        XCTAssertEqual(one.outputTokens, 1020)
        XCTAssertEqual(one.dailyCost.values.reduce(0, +), one.estimatedCost, accuracy: 1e-12)
        XCTAssertEqual(one.shortModelName, "Opus 5.6", "the badge is the session's own model")
    }

    func testForkedSessionOnlyAddsItsNewCalls() throws {
        let sessions = load()
        XCTAssertEqual(sessions["one"]?.modelTokens["claude-opus-5-6"]?.input, 10, "the older session keeps the call")
        XCTAssertEqual(sessions["two"]?.modelTokens["claude-opus-5-6"]?.input, 10)
    }

    func testActiveSessionIsAddedOnceAndSharesTheDedupe() throws {
        try transcript(Lines.assistant(id: "b", model: "claude-opus-5-6"), Lines.assistant(id: "c", model: "claude-opus-5-6"), to: "live")
        for id in ["live", "one"] {
            _ = try write(#"{"session_id":"\#(id)","cwd":"/p"}"#, to: "session-status/\(id).json")
        }
        let service = SessionListService(claudeDir: dir.path)
        let all = service.loadSessions()
        XCTAssertEqual(all.map(\.sessionId).sorted(), ["live", "one", "two"])
        XCTAssertEqual(all.first { $0.sessionId == "live" }?.modelTokens["claude-opus-5-6"]?.input, 10, "b was copied from two")
        XCTAssertEqual(service.loadSessions().map(\.modelTokens), all.map(\.modelTokens), "reloading must not change totals")
    }

    func testInvocationsListEachCallOnceIncludingSubagents() throws {
        let rows = Invocation.load(Array(load().values))
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.reduce(0) { $0 + $1.cost }, load().values.reduce(0) { $0 + $1.estimatedCost }, accuracy: 1e-12)
        XCTAssertTrue(Invocation.load([]).isEmpty)
    }

    func testNoClaudeFolder() {
        XCTAssertTrue(SessionListService(claudeDir: dir.path + "/nope").loadSessions().isEmpty)
    }
}
