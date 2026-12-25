import Foundation

// Token usage for transcripts, cached per file as one record per API call. A
// file that hasn't changed since the last scan isn't read again, and a file
// that grew is only read from where the previous scan stopped.
final class TranscriptUsageScanner {
    // One API response
    struct Call: Equatable {
        let messageId: String?
        let model: String
        let timestamp: Date?
        let day: String
        var tokens: DayTokens
    }

    struct Usage: Equatable {
        var perDay: [String: DayTokens] = [:]
        var perModel: [String: DayTokens] = [:]
        // model -> day -> tokens, for when each model was in use
        var perModelDay: [String: [String: DayTokens]] = [:]
        var total = DayTokens()

        mutating func add(_ call: Call) {
            total += call.tokens
            perDay[call.day, default: DayTokens()] += call.tokens
            perModel[call.model, default: DayTokens()] += call.tokens
            perModelDay[call.model, default: [:]][call.day, default: DayTokens()] += call.tokens
        }
    }

    private struct FileState {
        var offset: UInt64 = 0
        var partialLine = Data()
        var calls: [Call] = []
        // messageId -> position in `calls`
        var index: [String: Int] = [:]
    }

    private var states: [String: FileState] = [:]
    private let lock = NSLock()
    private let chunkSize: Int
    private let isoFormatter: ISO8601DateFormatter
    private let dayFormatter: DateFormatter

    init(chunkSize: Int = 1 << 20, timeZone: TimeZone = .current) {
        self.chunkSize = chunkSize
        isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = timeZone
    }

    /// Usage summed over one transcript
    func usage(atPath path: String) -> Usage {
        var seen = Set<String>()
        return usage(atPaths: [path], seen: &seen)
    }

    /// Usage summed over `paths`, leaving out calls already in `seen` and adding
    /// the rest to it. A resumed or forked session starts with a copy of the
    /// earlier session's calls, so passing one set through every session counts
    /// each call once, for the first session that has it.
    func usage(atPaths paths: [String], seen: inout Set<String>) -> Usage {
        var usage = Usage()
        for call in calls(atPaths: paths, seen: &seen) { usage.add(call) }
        return usage
    }

    /// The calls behind `usage(atPaths:seen:)`, in file order
    func calls(atPaths paths: [String], seen: inout Set<String>) -> [Call] {
        var result: [Call] = []
        for path in paths {
            for call in calls(atPath: path) {
                if let id = call.messageId, !seen.insert(id).inserted { continue }
                result.append(call)
            }
        }
        return result
    }

    /// Transcripts of the subagents a session started. Claude Code keeps them
    /// in a folder named after the session, workflow agents in subfolders of it.
    static func subagentTranscripts(ofSession transcriptPath: String) -> [String] {
        let folder = (transcriptPath as NSString).deletingPathExtension + "/subagents"
        guard let walker = FileManager.default.enumerator(atPath: folder) else { return [] }
        return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".jsonl") }.sorted().map { "\(folder)/\($0)" }
    }

    private func calls(atPath path: String) -> [Call] {
        lock.lock()
        defer { lock.unlock() }

        guard let size = JSONLReader.fileSize(atPath: path),
              let handle = FileHandle(forReadingAtPath: path) else {
            states[path] = nil
            return []
        }
        defer { try? handle.close() }

        var state = states[path] ?? FileState()
        // File shrank: it was truncated or replaced, so start over
        if size < state.offset { state = FileState() }

        if size > state.offset {
            do {
                try handle.seek(toOffset: state.offset)
                var partial = state.partialLine
                state.offset += try JSONLReader.readLines(from: handle, chunkSize: chunkSize, partial: &partial) { line in
                    add(line, to: &state)
                }
                state.partialLine = partial
            } catch {
                // Keep what was parsed; the next scan resumes from state.offset
            }
        }
        states[path] = state

        // A final line without a trailing newline is included but not committed
        if !state.partialLine.isEmpty { add(state.partialLine, to: &state) }
        return state.calls
    }

    private func add(_ line: Data, to state: inout FileState) {
        guard let parsed = TranscriptUsageLine(line) else { return }
        // One API response is split across lines (one per content block). Early
        // lines can carry partial output counts, so the last line wins.
        if let id = parsed.messageId, let i = state.index[id] {
            state.calls[i].tokens = parsed.tokens
            return
        }
        let date = parsed.timestamp.flatMap(isoFormatter.date(from:))
        if let id = parsed.messageId { state.index[id] = state.calls.count }
        state.calls.append(Call(messageId: parsed.messageId, model: parsed.model ?? "unknown", timestamp: date,
                                day: date.map(dayFormatter.string(from:)) ?? "unknown", tokens: parsed.tokens))
    }
}
