import Foundation

// $ per 1M tokens
struct ModelRates: Equatable {
    let input: Double
    let output: Double
    let cacheRead: Double
    // 5 minute cache writes, 1.25x input
    let cacheWrite: Double
    // 1 hour cache writes cost 2x input on every model
    var cacheWrite1h: Double { input * 2 }

    func cost(_ t: DayTokens) -> Double {
        (Double(t.input) * input + Double(t.output) * output + Double(t.cacheRead) * cacheRead +
         Double(t.cacheCreate - t.cacheCreate1h) * cacheWrite + Double(t.cacheCreate1h) * cacheWrite1h) / 1_000_000
    }
}

enum ModelPricing {
    // Opus 4.5 through Opus 5. Also used for sessions with no per-model data.
    static let opus = ModelRates(input: 5.0, output: 25.0, cacheRead: 0.50, cacheWrite: 6.25)
    // Opus 5.5 and 5.6; cache reads are 0.05x input
    static let opus55 = ModelRates(input: 4.0, output: 20.0, cacheRead: 0.20, cacheWrite: 5.00)
    // Claude 3 Opus, Opus 4 and Opus 4.1
    static let opusLegacy = ModelRates(input: 15.0, output: 75.0, cacheRead: 1.50, cacheWrite: 18.75)
    static let sonnet = ModelRates(input: 3.0, output: 15.0, cacheRead: 0.30, cacheWrite: 3.75)
    static let sonnet5 = ModelRates(input: 2.0, output: 10.0, cacheRead: 0.20, cacheWrite: 2.50)
    // Sonnet 5.5 and 5.6; cache reads are 0.05x input
    static let sonnet55 = ModelRates(input: 2.0, output: 10.0, cacheRead: 0.10, cacheWrite: 2.50)
    static let haiku = ModelRates(input: 1.0, output: 5.0, cacheRead: 0.10, cacheWrite: 1.25)
    // Prompts up to 100K tokens. Longer prompts cost 5x, which per-day totals
    // can't tell apart, so long Haiku 5.5 calls are underpriced.
    static let haiku55 = ModelRates(input: 0.10, output: 0.50, cacheRead: 0.01, cacheWrite: 0.125)
    // Fable 5 and 5.1 share per-token prices; 5.1 cut cache reads to a
    // quarter. Cache writes are the standard 1.25x input.
    static let fable5 = ModelRates(input: 10.0, output: 50.0, cacheRead: 1.00, cacheWrite: 12.50)
    static let fable51 = ModelRates(input: 10.0, output: 50.0, cacheRead: 0.25, cacheWrite: 12.50)
    static let fable52 = ModelRates(input: 8.0, output: 40.0, cacheRead: 0.20, cacheWrite: 10.00)

    /// Rates for a Claude model id, or nil when the id doesn't name a Claude
    /// family and version (gateway names such as "gateway.example.model"), so
    /// callers show no price instead of a made-up one. A release newer than
    /// this table gets its family's latest known rates. Mythos is priced as the
    /// Fable release of the same version.
    static func rates(for modelId: String) -> ModelRates? {
        guard let (family, major, minor) = version(of: modelId) else { return nil }
        let version = (major, minor)
        switch family {
        case "opus": return version < (4, 5) ? opusLegacy : version < (5, 5) ? opus : opus55
        case "sonnet": return version < (5, 0) ? sonnet : version < (5, 5) ? sonnet5 : sonnet55
        case "haiku": return version < (5, 5) ? haiku : haiku55
        default: return version < (5, 1) ? fable5 : version < (5, 2) ? fable51 : fable52
        }
    }

    /// Cost at the model's own rates; models without a price add nothing
    static func cost(_ tokens: DayTokens, model: String) -> Double {
        rates(for: model)?.cost(tokens) ?? 0
    }

    // One or two digits that aren't the start of a date
    private static let number = #"(\d{1,2})(?!\d)"#
    private static let family = "(opus|sonnet|haiku|fable|mythos)"
    private static let familyFirst = try! NSRegularExpression(pattern: "claude-\(family)-\(number)(?:-\(number))?")
    private static let versionFirst = try! NSRegularExpression(pattern: "claude-\(number)(?:-\(number))?-\(family)")

    // "claude-opus-5-6" -> (opus, 5, 6), "claude-opus-4-20250514" -> (opus, 4, 0),
    // "claude-3-5-sonnet-20241022" -> (sonnet, 3, 5)
    private static func version(of modelId: String) -> (family: String, major: Int, minor: Int)? {
        let id = modelId.lowercased()
        if let m = groups(in: id, matching: familyFirst), let major = Int(m[1]) {
            return (m[0], major, Int(m[2]) ?? 0)
        }
        if let m = groups(in: id, matching: versionFirst), let major = Int(m[0]) {
            return (m[2], major, Int(m[1]) ?? 0)
        }
        return nil
    }

    // Capture groups of the first match; a group that didn't take part is ""
    private static func groups(in text: String, matching regex: NSRegularExpression) -> [String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

// One row of the cost by model chart. `cost` is nil for a model with no known price.
struct ModelCostItem: Equatable {
    let model: String
    let cost: Double?

    /// Cost per model across sessions, highest first, then models with no price
    static func breakdown(_ sessions: [SessionInfo]) -> [ModelCostItem] {
        // Grouped by display name so dated ids of one model share a row
        var tokens: [String: Int] = [:]
        var costs: [String: Double] = [:]
        for s in sessions {
            for (id, t) in s.modelTokens {
                let name = ModelName.short(id)
                tokens[name, default: 0] += t.input + t.output + t.cacheRead + t.cacheCreate
                if let rates = ModelPricing.rates(for: id) { costs[name, default: 0] += rates.cost(t) }
            }
        }
        return tokens.filter { $0.value > 0 }
            .map { ModelCostItem(model: $0.key, cost: costs[$0.key]) }
            .sorted { ($0.cost ?? -1, $1.model) > ($1.cost ?? -1, $0.model) }
    }
}

extension SessionInfo {
    /// Cost per "yyyy-MM-dd" day, priced per model when the per-model
    /// breakdown exists, otherwise at Opus rates. Days that only used models
    /// with no price are present with a cost of 0.
    var dailyCost: [String: Double] {
        var costs: [String: Double] = [:]
        if !modelDailyTokens.isEmpty {
            for (model, perDay) in modelDailyTokens {
                let rates = ModelPricing.rates(for: model)
                for (day, tokens) in perDay { costs[day, default: 0] += rates?.cost(tokens) ?? 0 }
            }
        } else {
            for (day, tokens) in dailyTokens { costs[day] = tokens.estimatedCost }
        }
        return costs
    }
}
