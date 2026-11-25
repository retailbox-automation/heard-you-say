import Foundation

/// How the on-device model hands over a sentence.
public enum ParseMode: String, Codable, Sendable {
    /// Session with our own tools add_line_item / tick_checklist / flag_unclear; each tool copies words,
    /// code computes numbers.
    case toolsSpan = "tools_span"
    /// One guided-generation call into a `@Generable` list of spans (measured as A3 in the core run).
    case generableSpan = "generable_span"
}

/// Settings delivered by Firebase Remote Config, with defaults in code so the app works offline and on first launch.
/// Keys and defaults must match remoteconfig.template.json (a test checks it).
public struct HYSConfig: Sendable, Equatable {
    public var parseMode: ParseMode
    /// Cloud model for re-parsing a low-confidence sentence and for the pre-visit checklist.
    public var cloudModel: String
    /// Cloud model for the evening bid comparison and confirmation email.
    public var compareModel: String
    /// Master switch for every cloud call (the on-device path keeps working).
    public var cloudEnabled: Bool
    /// Default of the homeowner's "Check prices in the cloud" switch (on by default, owner's decision 25.11.2026).
    /// While the switch is off, sentence text is never sent anywhere: questionable sentences get a "?" and an
    /// Ask-now card on the phone.
    public var cloudCheckEveryPrice: Bool
    /// A sentence whose lowest line confidence is below this goes to the cloud (when enabled and allowed).
    public var cloudConfidenceThreshold: Double
    public var plausibility: PlausibilityRules
    /// Seconds the cloud check of one sentence may take before the device answer stands (`cloud_timeout_ms`).
    public var cloudTimeout: Double = 8
    /// Seconds the first (on-device or hybrid) answer may take (`device_timeout_ms`); the hybrid model's own
    /// cloud fallback can otherwise hold a sentence for minutes when Gemini is overloaded.
    public var deviceTimeout: Double = 20

    /// parse_mode default follows the core measurement (variant A4: our own tools, the price handed over as
    /// words, the number computed by code); it won on two independent sentence sets.
    public static let `default` = HYSConfig(
        parseMode: .toolsSpan, cloudModel: "gemini-3.5-flash-lite", compareModel: "gemini-3.5-flash-lite",
        cloudEnabled: true, cloudCheckEveryPrice: true, cloudConfidenceThreshold: 0.6, plausibility: .default)

    public init(parseMode: ParseMode, cloudModel: String, compareModel: String, cloudEnabled: Bool, cloudCheckEveryPrice: Bool = true,
                cloudConfidenceThreshold: Double, plausibility: PlausibilityRules) {
        self.parseMode = parseMode
        self.cloudModel = cloudModel
        self.compareModel = compareModel
        self.cloudEnabled = cloudEnabled
        self.cloudCheckEveryPrice = cloudCheckEveryPrice
        self.cloudConfidenceThreshold = cloudConfidenceThreshold
        self.plausibility = plausibility
    }

    public enum Key {
        public static let parseMode = "parse_mode"
        public static let cloudModel = "cloud_model"
        public static let compareModel = "compare_model"
        public static let cloudEnabled = "cloud_enabled"
        public static let cloudCheckEveryPrice = "cloud_check_every_price"
        public static let cloudConfidenceThreshold = "cloud_confidence_threshold"
        public static let plausibilityRules = "plausibility_rules"
        public static let cloudTimeoutMs = "cloud_timeout_ms"
        public static let deviceTimeoutMs = "device_timeout_ms"
    }

    /// Builds the config from Remote Config string values. A value that does not parse keeps its default
    /// and its key is appended to `problems` so the caller can log it. Unknown keys are ignored
    /// (the template also carries Web-only keys).
    public init(remoteValues v: [String: String], problems: inout [String]) {
        var c = HYSConfig.default
        if let s = v[Key.parseMode] {
            if let m = ParseMode(rawValue: s) { c.parseMode = m } else { problems.append(Key.parseMode) }
        }
        if let s = v[Key.cloudModel] {
            if !s.isEmpty { c.cloudModel = s } else { problems.append(Key.cloudModel) }
        }
        if let s = v[Key.compareModel] {
            if !s.isEmpty { c.compareModel = s } else { problems.append(Key.compareModel) }
        }
        if let s = v[Key.cloudEnabled] {
            switch s.lowercased() {
            case "true": c.cloudEnabled = true
            case "false": c.cloudEnabled = false
            default:
                c.cloudEnabled = false  // an unreadable kill switch fails closed
                problems.append(Key.cloudEnabled)
            }
        }
        if let s = v[Key.cloudCheckEveryPrice] {
            switch s.lowercased() {
            case "true": c.cloudCheckEveryPrice = true
            case "false": c.cloudCheckEveryPrice = false
            default:
                c.cloudCheckEveryPrice = false  // unreadable: fails closed (off)
                problems.append(Key.cloudCheckEveryPrice)
            }
        }
        if let s = v[Key.cloudConfidenceThreshold] {
            if let d = Double(s), (0...1).contains(d) { c.cloudConfidenceThreshold = d } else { problems.append(Key.cloudConfidenceThreshold) }
        }
        for (key, set) in [(Key.cloudTimeoutMs, { (c: inout HYSConfig, t: Double) in c.cloudTimeout = t }),
                           (Key.deviceTimeoutMs, { (c: inout HYSConfig, t: Double) in c.deviceTimeout = t })] {
            guard let s = v[key] else { continue }
            if let ms = Int(s), ms > 0, ms <= 120_000 { set(&c, Double(ms) / 1000) } else { problems.append(key) }
        }
        if let s = v[Key.plausibilityRules] {
            if let r = try? JSONDecoder().decode(PlausibilityRules.self, from: Data(s.utf8)) { c.plausibility = r } else { problems.append(Key.plausibilityRules) }
        }
        self = c
    }

    public struct InvalidValues: Error, Equatable {
        public let keys: [String]
    }

    /// Strict variant for tests and tooling: throws when any value does not parse.
    public init(remoteValues v: [String: String]) throws {
        var problems: [String] = []
        self.init(remoteValues: v, problems: &problems)
        if !problems.isEmpty { throw InvalidValues(keys: problems) }
    }
}
