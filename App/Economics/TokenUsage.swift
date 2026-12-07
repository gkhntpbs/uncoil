import CryptoKit
import Foundation

/// One model response's token counts, read from an agent's own transcript.
///
/// Tokens are the fact; money is computed from them on read with
/// `ModelPricing`, so a price correction reaches back over the whole history.
/// The folder the agent ran in is kept instead of a project id: which project
/// a folder belongs to is decided on read, so a project added later still
/// collects its past.
struct TokenUsageRecord: Codable, Equatable, Identifiable {
    var id: UUID
    var at: Date
    var provider: AgentProvider
    var model: String
    var cwd: String
    /// Uncached input. Codex reports cached tokens *inside* its input count;
    /// the importer subtracts them so every provider means the same thing.
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWrite5mTokens: Int = 0
    var cacheWrite1hTokens: Int = 0
    var webSearches: Int = 0
    /// Priced at the model's fast-mode rate.
    var isFast: Bool = false
    /// Which account's config root the transcript came from: a profile's
    /// directory name, or nil for the provider's default account.
    var account: String?
    /// US-only inference: a 1.1× multiplier.
    var isUSOnly: Bool = false

    var totalTokens: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheWrite5mTokens + cacheWrite1hTokens
    }
}

/// Agent work and prompts recovered from a transcript, for time Uncoil did not
/// watch itself — sessions from before recording began, or run in another
/// terminal.
struct ImportedActivity: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        /// A stretch of the agent producing output or running tools.
        case agent
        /// The user sent a prompt.
        case prompt
    }

    var id: UUID
    var kind: Kind
    var provider: AgentProvider
    var model: String?
    var cwd: String
    var start: Date
    var end: Date
}

extension UUID {
    /// The same text always gives the same id, so importing a transcript twice
    /// adds nothing the second time.
    static func stable(_ text: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// What a model's tokens would cost at the provider's published API prices.
///
/// For a subscriber this is not what they paid: it is what the same work
/// would have cost on the API, which is how a subscription's worth is judged.
/// The interface always calls it that. Prices are USD per million tokens.
struct ModelPrice: Equatable {
    var input: Decimal
    var output: Decimal
    /// Cache reads as a fraction of the input price.
    var cacheReadMultiplier: Decimal = 0.1
    var cacheWrite5mMultiplier: Decimal = 1.25
    var cacheWrite1hMultiplier: Decimal = 2
    var fastInput: Decimal?
    var fastOutput: Decimal?
    /// Some models charge more once a prompt passes a length.
    var longPrompt: (threshold: Int, input: Decimal, output: Decimal)?

    static func == (lhs: ModelPrice, rhs: ModelPrice) -> Bool {
        lhs.input == rhs.input && lhs.output == rhs.output
            && lhs.cacheReadMultiplier == rhs.cacheReadMultiplier
            && lhs.fastInput == rhs.fastInput && lhs.fastOutput == rhs.fastOutput
            && lhs.longPrompt?.threshold == rhs.longPrompt?.threshold
    }
}

enum ModelPricing {
    /// Where the prices come from, shown next to every figure derived from them.
    enum Basis: String {
        /// The provider's own price list.
        case published
        /// Third-party price trackers: the provider's list was not available.
        case reported
        /// Typed in by the user; wins over the table.
        case custom
    }

    /// The user's own prices, by model id (lower-case). Set from the main
    /// actor, read wherever a cost is worked out.
    static var overrides: [String: ModelPrice] {
        get { overrideLock.withLock { overrideStore } }
        set { overrideLock.withLock { overrideStore = newValue } }
    }
    nonisolated(unsafe) private static var overrideStore: [String: ModelPrice] = [:]
    private static let overrideLock = NSLock()

    static func normalized(_ model: String) -> String {
        model.lowercased().replacingOccurrences(of: "[1m]", with: "").trimmingCharacters(in: .whitespaces)
    }

    struct Entry {
        var prefix: String
        var price: ModelPrice
        var basis: Basis
    }

    /// Longest prefix first, so `opus-5-5` is found before `opus-5`.
    /// Anthropic: platform.claude.com/docs/en/about-claude/pricing (Dec 2026).
    /// OpenAI: third-party trackers (Dec 2026); OpenAI's own page was not
    /// checked, hence `reported`, and only models two trackers agreed on.
    /// A model missing here is counted in tokens and shown as unpriced —
    /// never guessed.
    static let table: [Entry] = [
        Entry(prefix: "claude-fable-5-2", price: ModelPrice(input: 8, output: 40, cacheReadMultiplier: 0.025, fastInput: 16, fastOutput: 80), basis: .published),
        Entry(prefix: "claude-mythos-5-2", price: ModelPrice(input: 8, output: 40, cacheReadMultiplier: 0.025, fastInput: 16, fastOutput: 80), basis: .published),
        Entry(prefix: "claude-fable-5-1", price: ModelPrice(input: 10, output: 50, cacheReadMultiplier: 0.025), basis: .published),
        Entry(prefix: "claude-mythos-5-1", price: ModelPrice(input: 10, output: 50, cacheReadMultiplier: 0.025), basis: .published),
        Entry(prefix: "claude-fable-5", price: ModelPrice(input: 10, output: 50), basis: .published),
        Entry(prefix: "claude-mythos-5", price: ModelPrice(input: 10, output: 50), basis: .published),
        Entry(prefix: "claude-opus-5-5", price: ModelPrice(input: 4, output: 20, cacheReadMultiplier: 0.05, fastInput: 8, fastOutput: 40), basis: .published),
        Entry(prefix: "claude-opus-5", price: ModelPrice(input: 5, output: 25, fastInput: 10, fastOutput: 50), basis: .published),
        Entry(prefix: "claude-opus-4-8", price: ModelPrice(input: 5, output: 25), basis: .published),
        Entry(prefix: "claude-opus-4-7", price: ModelPrice(input: 5, output: 25), basis: .published),
        Entry(prefix: "claude-opus-4-6", price: ModelPrice(input: 5, output: 25), basis: .published),
        Entry(prefix: "claude-opus-4-5", price: ModelPrice(input: 5, output: 25), basis: .published),
        Entry(prefix: "claude-opus-4", price: ModelPrice(input: 15, output: 75), basis: .published),
        Entry(prefix: "claude-sonnet-5-5", price: ModelPrice(input: 2, output: 10, cacheReadMultiplier: 0.05), basis: .published),
        Entry(prefix: "claude-sonnet-5", price: ModelPrice(input: 2, output: 10), basis: .published),
        Entry(prefix: "claude-sonnet-4", price: ModelPrice(input: 3, output: 15), basis: .published),
        Entry(prefix: "claude-haiku-5-5", price: ModelPrice(input: 0.1, output: 0.5, longPrompt: (100_000, 0.5, 2.5)), basis: .published),
        Entry(prefix: "claude-haiku-4-5", price: ModelPrice(input: 1, output: 5), basis: .published),
        Entry(prefix: "gpt-6.2-sol", price: ModelPrice(input: 2, output: 10, cacheReadMultiplier: 0.05), basis: .reported),
        Entry(prefix: "gpt-6.1-sol", price: ModelPrice(input: 2, output: 10, cacheReadMultiplier: 0.05), basis: .reported),
        Entry(prefix: "gpt-6.1-terra", price: ModelPrice(input: 1, output: 5, cacheReadMultiplier: 0.05), basis: .reported),
    ].sorted { $0.prefix.count > $1.prefix.count }

    /// The table entry for a model id as transcripts write it — with or
    /// without a date suffix or a `[1m]` context tag.
    static func entry(for model: String) -> Entry? {
        let id = normalized(model)
        if let custom = overrides[id] { return Entry(prefix: id, price: custom, basis: .custom) }
        return tableEntry(for: id)
    }

    /// The table's own price, ignoring the user's.
    static func tableEntry(for model: String) -> Entry? {
        let id = normalized(model)
        return table.first { id == $0.prefix || id.hasPrefix($0.prefix + "-") || id.hasPrefix($0.prefix + "@") }
    }

    /// USD at API prices; nil when the model is not in the table.
    static func cost(_ usage: TokenUsageRecord) -> Decimal? {
        guard let price = entry(for: usage.model)?.price else { return nil }
        var input = price.input
        var output = price.output
        if usage.isFast, let fastInput = price.fastInput, let fastOutput = price.fastOutput {
            input = fastInput
            output = fastOutput
        }
        let prompt = usage.inputTokens + usage.cacheReadTokens + usage.cacheWrite5mTokens + usage.cacheWrite1hTokens
        if let long = price.longPrompt, prompt > long.threshold {
            input = long.input
            output = long.output
        }
        let million = Decimal(1_000_000)
        var total = Decimal(usage.inputTokens) * input
        total += Decimal(usage.outputTokens) * output
        total += Decimal(usage.cacheReadTokens) * input * price.cacheReadMultiplier
        total += Decimal(usage.cacheWrite5mTokens) * input * price.cacheWrite5mMultiplier
        total += Decimal(usage.cacheWrite1hTokens) * input * price.cacheWrite1hMultiplier
        total /= million
        if usage.isUSOnly { total *= Decimal(string: "1.1")! }
        // Web search: $10 per 1,000 on the Claude API.
        if usage.provider == .claude { total += Decimal(usage.webSearches) / 100 }
        return total
    }
}
