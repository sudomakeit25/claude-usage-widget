import SwiftUI

// A single API call from a session's transcript or one of its subagents'
struct Invocation: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let sessionId: String
    let projectName: String
    let model: String
    let tokens: DayTokens
    // 0 when the model has no known price; see `hasPrice`
    let cost: Double
    let hasPrice: Bool

    var inputTokens: Int { tokens.input }
    var outputTokens: Int { tokens.output }
    var cacheRead: Int { tokens.cacheRead }
    var cacheWrite: Int { tokens.cacheCreate }

    init(call: TranscriptUsageScanner.Call, session: SessionInfo) {
        timestamp = call.timestamp ?? session.startTime
        sessionId = session.sessionId
        projectName = session.projectName
        model = call.model
        tokens = call.tokens
        let rates = ModelPricing.rates(for: call.model)
        cost = rates?.cost(call.tokens) ?? 0
        hasPrice = rates != nil
    }

    /// Every call made by `sessions` and their subagents, each once. Oldest
    /// session first, so a call copied into a fork stays with the original.
    static func load(_ sessions: [SessionInfo]) -> [Invocation] {
        let scanner = TranscriptUsageScanner()
        var seen = Set<String>()
        return sessions.sorted { ($0.startTime, $0.sessionId) < ($1.startTime, $1.sessionId) }.flatMap { session -> [Invocation] in
            guard let path = session.transcriptPath else { return [] }
            let paths = [path] + TranscriptUsageScanner.subagentTranscripts(ofSession: path)
            return scanner.calls(atPaths: paths, seen: &seen).map { Invocation(call: $0, session: session) }
        }
    }
}

struct InvocationsView: View {
    let sessions: [SessionInfo]
    @State private var invocations: [Invocation] = []
    @State private var isLoading = false
    @State private var sortOrder: [KeyPathComparator<Invocation>] = [
        .init(\.timestamp, order: .reverse)
    ]
    @State private var modelFilter: String? = nil
    @State private var sessionFilter: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            header

            if isLoading {
                VStack { Spacer(); ProgressView("Scanning transcripts..."); Spacer() }
            } else {
                Table(filtered, sortOrder: $sortOrder) {
                    TableColumn("Time", value: \.timestamp) { inv in
                        Text(formatDate(inv.timestamp)).font(.system(.body, design: .monospaced))
                    }
                    .width(min: 170, ideal: 190)

                    TableColumn("Model", value: \.model) { inv in
                        Text(inv.model).font(.system(.body, design: .monospaced))
                    }
                    .width(min: 180, ideal: 220)

                    TableColumn("Project", value: \.projectName) { inv in
                        Text(inv.projectName).foregroundStyle(.secondary)
                    }
                    .width(min: 150, ideal: 180)

                    TableColumn("In", value: \.inputTokens) { inv in
                        Text(numberFormat(inv.inputTokens))
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(60)

                    TableColumn("Out", value: \.outputTokens) { inv in
                        Text(numberFormat(inv.outputTokens))
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(70)

                    TableColumn("Cache Write", value: \.cacheWrite) { inv in
                        Text(inv.cacheWrite == 0 ? "—" : numberFormat(inv.cacheWrite))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(inv.cacheWrite == 0 ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(90)

                    TableColumn("Cache Read", value: \.cacheRead) { inv in
                        Text(inv.cacheRead == 0 ? "—" : numberFormat(inv.cacheRead))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(inv.cacheRead == 0 ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(100)

                    TableColumn("Cost", value: \.cost) { inv in
                        Text(inv.hasPrice ? String(format: "$%.4f", inv.cost) : "no price")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(80)
                }
            }
        }
        .onAppear(perform: loadInvocations)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Recent Invocations")
                .font(.title3.weight(.semibold))

            Spacer()

            if !invocations.isEmpty {
                Text("\(filtered.count) invocations · \(String(format: "$%.2f", filtered.reduce(0) { $0 + $1.cost })) total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Menu(modelFilter ?? "All Models") {
                Button("All Models") { modelFilter = nil }
                ForEach(uniqueModels, id: \.self) { m in
                    Button(m) { modelFilter = m }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var filtered: [Invocation] {
        var items = invocations
        if let m = modelFilter { items = items.filter { $0.model == m } }
        if let s = sessionFilter { items = items.filter { $0.sessionId == s } }
        return items.sorted(using: sortOrder)
    }

    private var uniqueModels: [String] {
        Array(Set(invocations.map(\.model))).sorted()
    }

    private func loadInvocations() {
        guard invocations.isEmpty else { return }
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let sorted = Invocation.load(sessions).sorted { $0.timestamp > $1.timestamp }
            DispatchQueue.main.async {
                self.invocations = sorted
                self.isLoading = false
            }
        }
    }

    private func formatDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M/d/yy, h:mm:ss a"
        return f.string(from: d)
    }

    private func numberFormat(_ n: Int) -> String {
        if n == 0 { return "0" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
