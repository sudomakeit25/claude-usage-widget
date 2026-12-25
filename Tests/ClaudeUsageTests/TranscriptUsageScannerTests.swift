import XCTest
@testable import ClaudeUsage

final class TranscriptUsageScannerTests: TranscriptTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    func testPerDayPerModelAndDedupe() throws {
        let text = [
            Lines.user,
            Lines.assistant(id: "a", timestamp: "2026-10-26T23:00:00.000Z"),
            Lines.assistant(id: "a", timestamp: "2026-10-26T23:00:00.000Z"),
            Lines.assistant(id: "b", model: "claude-sonnet-5-5", timestamp: "2026-10-27T01:00:00.000Z"),
            Lines.toolResult,
        ].joined(separator: "\n") + "\n"
        let path = try write(text)
        let usage = TranscriptUsageScanner(timeZone: utc).usage(atPath: path)

        let one = DayTokens(input: 10, output: 20, cacheRead: 900, cacheCreate: 90)
        XCTAssertEqual(usage.total, DayTokens(input: 20, output: 40, cacheRead: 1800, cacheCreate: 180))
        XCTAssertEqual(usage.perDay, ["2026-10-26": one, "2026-10-27": one])
        XCTAssertEqual(usage.perModel, ["claude-opus-5-5": one, "claude-sonnet-5-5": one])
        XCTAssertEqual(usage.perModelDay, ["claude-opus-5-5": ["2026-10-26": one], "claude-sonnet-5-5": ["2026-10-27": one]])
    }

    func testPerModelDayTracksFirstAndLastDayOfEachModel() throws {
        // Lines out of date order, a model switch and back, and a repeat id
        let text = [
            Lines.assistant(id: "c", timestamp: "2026-10-30T10:00:00.000Z"),
            Lines.assistant(id: "a", timestamp: "2026-10-01T10:00:00.000Z"),
            Lines.assistant(id: "b", model: "claude-fable-5-1", timestamp: "2026-10-15T10:00:00.000Z"),
            Lines.assistant(id: "b", model: "claude-fable-5-1", timestamp: "2026-10-15T10:00:00.000Z"),
            Lines.assistant(id: "d", timestamp: "2026-10-15T11:00:00.000Z"),
        ].joined(separator: "\n") + "\n"
        let path = try write(text)
        let usage = TranscriptUsageScanner(timeZone: utc).usage(atPath: path)

        XCTAssertEqual(usage.perModelDay["claude-opus-5-5"]?.keys.sorted(), ["2026-10-01", "2026-10-15", "2026-10-30"])
        XCTAssertEqual(usage.perModelDay["claude-fable-5-1"], ["2026-10-15": DayTokens(input: 10, output: 20, cacheRead: 900, cacheCreate: 90)])
        // Every token in perModelDay is also in the totals, and only once
        let summed = usage.perModelDay.values.flatMap(\.values).reduce(into: DayTokens()) { $0 += $1 }
        XCTAssertEqual(summed, usage.total)
    }

    func testSameIdIsCountedOnceEvenWhenInterleaved() throws {
        let text = [Lines.assistant(id: "a"), Lines.assistant(id: "b"), Lines.assistant(id: "a")].joined(separator: "\n") + "\n"
        let path = try write(text)
        XCTAssertEqual(TranscriptUsageScanner().usage(atPath: path).total.input, 20)
    }

    func testLastLineOfAResponseReplacesPartialUsage() throws {
        // Subagent transcripts log a partial output count first
        let scanner = TranscriptUsageScanner()
        let path = try write(Lines.assistant(id: "a", output: 2) + "\n")
        XCTAssertEqual(scanner.usage(atPath: path).total.output, 2)
        try append(Lines.assistant(id: "a", output: 450), to: path)
        XCTAssertEqual(scanner.usage(atPath: path).total.output, 450, "final line not yet ended by a newline")
        try append("\n" + Lines.assistant(id: "b", output: 5) + "\n", to: path)
        XCTAssertEqual(scanner.usage(atPath: path).total.output, 455)
    }

    func testOneHourCacheWritesAreReadSeparately() throws {
        let text = [Lines.assistant(id: "a", cacheCreate: 90, cacheCreate1h: 60), Lines.assistant(id: "b", cacheCreate: 10),
                    // More than the total can't happen; never let it make the 5 minute part negative
                    Lines.assistant(id: "c", cacheCreate: 1, cacheCreate1h: 7)].joined(separator: "\n") + "\n"
        let total = TranscriptUsageScanner().usage(atPath: try write(text)).total
        XCTAssertEqual(total.cacheCreate, 101)
        XCTAssertEqual(total.cacheCreate1h, 61)
    }

    func testCallsCopiedIntoAForkCountOnceInEitherOrder() throws {
        let original = try write([Lines.assistant(id: "a"), Lines.assistant(id: "b")].joined(separator: "\n") + "\n", to: "one.jsonl")
        let fork = try write([Lines.assistant(id: "a"), Lines.assistant(id: "b"), Lines.assistant(id: "c")].joined(separator: "\n") + "\n", to: "two.jsonl")
        let scanner = TranscriptUsageScanner()
        var seen = Set<String>()
        XCTAssertEqual(scanner.usage(atPaths: [original], seen: &seen).total.input, 20)
        XCTAssertEqual(scanner.usage(atPaths: [fork], seen: &seen).total.input, 10)
        seen = []
        XCTAssertEqual(scanner.usage(atPaths: [fork, original], seen: &seen).total.input, 30)
        seen = []
        XCTAssertEqual(scanner.usage(atPaths: [], seen: &seen), .init())
        // Once the original is deleted, the fork's copies count
        try FileManager.default.removeItem(atPath: original)
        XCTAssertEqual(scanner.usage(atPaths: [original, fork], seen: &seen).total.input, 30)
    }

    func testCallsWithoutAnIdAreAllCounted() throws {
        let line = #"{"type":"assistant","message":{"usage":{"input_tokens":5}}}"#
        XCTAssertEqual(TranscriptUsageScanner().usage(atPath: try write(line + "\n" + line + "\n")).total.input, 10)
    }

    func testMissingTimestampAndModelBinToUnknown() throws {
        let line = #"{"type":"assistant","message":{"usage":{"input_tokens":5}}}"#
        let path = try write(line + "\n")
        let usage = TranscriptUsageScanner().usage(atPath: path)
        XCTAssertEqual(usage.perDay["unknown"]?.input, 5)
        XCTAssertEqual(usage.perModel["unknown"]?.input, 5)
        XCTAssertEqual(usage.perModelDay["unknown"]?["unknown"]?.input, 5)
    }

    func testEmptyMissingAndMalformed() throws {
        let scanner = TranscriptUsageScanner()
        XCTAssertEqual(scanner.usage(atPath: try write("", to: "empty.jsonl")), .init())
        XCTAssertEqual(scanner.usage(atPath: dir.appendingPathComponent("nope.jsonl").path), .init())
        // A line mentioning "usage" that isn't valid JSON is skipped, not fatal
        let path = try write(#"{"usage": broken"# + "\n" + Lines.assistant(id: "a") + "\n", to: "bad.jsonl")
        XCTAssertEqual(scanner.usage(atPath: path).total.input, 10)
    }

    func testChunkSizeDoesNotChangeResult() throws {
        let text = (0..<20).map { Lines.assistant(id: "m\($0 / 2)") }.joined(separator: "\n") + "\n"
        let path = try write(text)
        let expected = TranscriptUsageScanner(timeZone: utc).usage(atPath: path)
        XCTAssertEqual(expected.total.input, 100)
        for chunk in [1, 13, 4096] {
            XCTAssertEqual(TranscriptUsageScanner(chunkSize: chunk, timeZone: utc).usage(atPath: path), expected, "chunk \(chunk)")
        }
    }

    func testIncrementalGrowthAndTruncation() throws {
        let scanner = TranscriptUsageScanner()
        let path = try write(Lines.assistant(id: "a") + "\n")
        XCTAssertEqual(scanner.usage(atPath: path).total.input, 10)
        XCTAssertEqual(scanner.usage(atPath: path).total.input, 10, "unchanged file must not double count")
        try append(Lines.assistant(id: "a") + "\n" + Lines.assistant(id: "b") + "\n", to: path)
        XCTAssertEqual(scanner.usage(atPath: path).total.input, 20)
        _ = try write(Lines.assistant(id: "z", input: 7) + "\n")
        XCTAssertEqual(scanner.usage(atPath: path).total.input, 7)
    }
}
