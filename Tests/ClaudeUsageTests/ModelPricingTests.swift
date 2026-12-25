import XCTest
@testable import ClaudeUsage

final class ModelPricingTests: XCTestCase {
    func testRatesPerModel() {
        XCTAssertEqual(ModelPricing.rates(for: "claude-fable-5"), ModelPricing.fable5)
        XCTAssertEqual(ModelPricing.rates(for: "claude-fable-5-1"), ModelPricing.fable51)
        XCTAssertEqual(ModelPricing.rates(for: "claude-fable-5-2"), ModelPricing.fable52)
        XCTAssertEqual(ModelPricing.rates(for: "claude-mythos-5-1"), ModelPricing.fable51)
        XCTAssertEqual(ModelPricing.rates(for: "CLAUDE-FABLE-5-1"), ModelPricing.fable51)
        XCTAssertEqual(ModelPricing.rates(for: "claude-haiku-4-5-20251001"), ModelPricing.haiku)
        XCTAssertEqual(ModelPricing.rates(for: "claude-sonnet-4-6"), ModelPricing.sonnet)
        XCTAssertEqual(ModelPricing.rates(for: "claude-haiku-5-5"), ModelPricing.haiku55)
        XCTAssertEqual(ModelPricing.rates(for: "claude-sonnet-4-20250514"), ModelPricing.sonnet)
        XCTAssertEqual(ModelPricing.rates(for: "claude-3-5-sonnet-20241022"), ModelPricing.sonnet)
        XCTAssertEqual(ModelPricing.rates(for: "claude-sonnet-5"), ModelPricing.sonnet5)
        XCTAssertEqual(ModelPricing.rates(for: "claude-sonnet-5-6"), ModelPricing.sonnet55)
        for id in ["claude-opus-5-5", "claude-opus-5-6", "claude-opus-5-6[1m]", "us.anthropic.claude-opus-5-6-v1"] {
            XCTAssertEqual(ModelPricing.rates(for: id), ModelPricing.opus55, id)
        }
        for id in ["claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5-20251101", "claude-opus-4-5@20251101"] {
            XCTAssertEqual(ModelPricing.rates(for: id), ModelPricing.opus, id)
        }
        for id in ["claude-opus-4-1-20250805", "claude-opus-4-0", "claude-opus-4-20250514", "claude-3-opus-20240229"] {
            XCTAssertEqual(ModelPricing.rates(for: id), ModelPricing.opusLegacy, id)
        }
        // An unreleased version gets its family's newest rates
        XCTAssertEqual(ModelPricing.rates(for: "claude-fable-5-3"), ModelPricing.fable52)
        XCTAssertEqual(ModelPricing.rates(for: "claude-opus-6"), ModelPricing.opus55)
    }

    func testModelsWithoutAKnownPrice() {
        for id in ["gateway.example.model", "gateway.example.high", "anthropic.Claude.Opus",
                   "<synthetic>", "unknown", "", "claude-instant", "claude-opus", "5-5-opus-claude", "gpt-5-5"] {
            XCTAssertNil(ModelPricing.rates(for: id), id)
            XCTAssertEqual(ModelPricing.cost(DayTokens(input: 1_000_000), model: id), 0, id)
        }
    }

    func testOneHourCacheWritesCostTwiceInput() {
        let m = 1_000_000
        let mixed = DayTokens(cacheCreate: 3 * m, cacheCreate1h: 2 * m)
        XCTAssertEqual(ModelPricing.opus55.cost(mixed), 5 + 2 * 8, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.fable52.cost(mixed), 10 + 2 * 16, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.opus.cost(DayTokens(cacheCreate: m, cacheCreate1h: m)), 10, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.opus.cost(DayTokens(cacheCreate: m)), 6.25, accuracy: 1e-9)
    }

    func testCostUsesEveryTokenKind() {
        let t = DayTokens(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheCreate: 1_000_000)
        XCTAssertEqual(ModelPricing.fable52.cost(t), 8 + 40 + 0.20 + 10, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.fable5.cost(t), 10 + 50 + 1 + 12.5, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.fable51.cost(DayTokens()), 0)
        XCTAssertEqual(ModelPricing.opus55.cost(t), 4 + 20 + 0.20 + 5, accuracy: 1e-9)
        XCTAssertEqual(ModelPricing.opus.cost(t), 5 + 25 + 0.50 + 6.25, accuracy: 1e-9)
    }

    private func session(model: [String: DayTokens] = [:], daily: [String: [String: DayTokens]] = [:],
                         dayTokens: [String: DayTokens] = [:], live: Double? = nil) -> SessionInfo {
        SessionInfo(sessionId: "s", projectPath: "/p", projectName: "p", startTime: Date(), durationMinutes: 0,
                    userMessageCount: 0, assistantMessageCount: 0, firstPrompt: "", toolCounts: [:],
                    inputTokens: 1_000_000, outputTokens: 0, dailyTokens: dayTokens, modelTokens: model,
                    modelDailyTokens: daily, linesAdded: 0, linesRemoved: 0, transcriptPath: nil, liveCostUsd: live)
    }

    func testSessionCostPricesEachModel() {
        let m = DayTokens(input: 1_000_000)
        XCTAssertEqual(session(model: ["claude-fable-5-1": m, "claude-opus-5-5": m]).estimatedCost, 10 + 4, accuracy: 1e-9)
        // No per-model data: whole session at current Opus rates
        XCTAssertEqual(session().estimatedCost, 5, accuracy: 1e-9)
        // Live cost from Claude Code wins
        XCTAssertEqual(session(model: ["claude-fable-5-1": m], live: 3).estimatedCost, 3)
        // A model with no price adds nothing, and never falls back to Opus rates
        XCTAssertEqual(session(model: ["gateway.example.model": m, "claude-opus-5-6": m]).estimatedCost, 4, accuracy: 1e-9)
        XCTAssertEqual(session(model: ["gateway.example.model": m]).estimatedCost, 0)
    }

    func testCostBreakdownOrderAndUnpricedModels() {
        let m = DayTokens(input: 1_000_000)
        let rows = ModelCostItem.breakdown([
            session(model: ["claude-opus-5-6": m, "gateway.example.model": m, "<synthetic>": DayTokens()]),
            session(model: ["claude-fable-5-1": m, "claude-opus-5-6": m, "claude-haiku-4-5-20251001": m, "claude-haiku-4-5": m]),
        ])
        XCTAssertEqual(rows, [ModelCostItem(model: "Fable 5.1", cost: 10), ModelCostItem(model: "Opus 5.6", cost: 8),
                              ModelCostItem(model: "Haiku 4.5", cost: 2), ModelCostItem(model: "gateway.example.model", cost: nil)])
        XCTAssertTrue(ModelCostItem.breakdown([]).isEmpty)
    }

    func testBadgeModelIgnoresSubagents() {
        var s = session(model: ["claude-opus-5-6": DayTokens(output: 10), "claude-sonnet-5-6": DayTokens(output: 99)])
        XCTAssertEqual(s.shortModelName, "Sonnet 5.6")
        s.mainModelTokens = ["claude-opus-5-6": DayTokens(output: 10)]
        XCTAssertEqual(s.shortModelName, "Opus 5.6")
    }

    func testDailyCostSplitsByDayAndModel() {
        let m = DayTokens(input: 1_000_000)
        let s = session(daily: ["claude-fable-5-2": ["2026-11-01": m], "claude-opus-5-5": ["2026-11-01": m, "2026-11-02": m]],
                        dayTokens: ["2026-11-01": m, "2026-11-02": m])
        XCTAssertEqual(s.dailyCost["2026-11-01"] ?? 0, 8 + 4, accuracy: 1e-9)
        XCTAssertEqual(s.dailyCost["2026-11-02"] ?? 0, 4, accuracy: 1e-9)
        // Without the per-model breakdown, days fall back to current Opus rates
        XCTAssertEqual(session(dayTokens: ["2026-11-01": m]).dailyCost, ["2026-11-01": 5])
        XCTAssertTrue(session().dailyCost.isEmpty)
        // A day spent only on a model with no price is there, at 0
        XCTAssertEqual(session(daily: ["gateway.example.model": ["2026-11-01": m]], dayTokens: ["2026-11-01": m]).dailyCost, ["2026-11-01": 0])
    }
}
