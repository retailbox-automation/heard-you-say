import FirebaseAILogic
import FirebaseAppCheck
import FirebaseAuth
import FirebaseCore
import FirebaseRemoteConfig
import Foundation
import FoundationModels
import HYSCore
import HYSTools

/// Apple's on-device model as reported in `GenerateContentResponse.modelVersion` by Firebase AI Logic.
let appleOnDeviceModelVersion = "apple-foundation-models-system-language-model"

/// Who answered, from the response's model version (R2: iOS reports the cloud model name or the Apple model).
func inferenceSource(modelVersion: String?, fallbackCloudModel: String) -> InferenceSource {
    guard let v = modelVersion, !v.isEmpty else { return .cloud(fallbackCloudModel) }
    return v == appleOnDeviceModelVersion ? .device : .cloud(v)
}

/// A `SentenceModel` that goes through Firebase AI Logic.
/// - `hybrid`: `HybridModel(primary: Apple Foundation Models on the device, secondary: Gemini in the cloud)`;
///   the cloud answers only when the on-device model is unavailable.
/// - `onDeviceOnly`: Apple Foundation Models through AI Logic, never the cloud.
/// - `cloudOnly`: Gemini through AI Logic (the router's cloud check, only while sentence text may leave).
public struct FirebaseSentenceModel: SentenceModel {
    public enum Kind: Sendable { case hybrid, onDeviceOnly, cloudOnly }

    let ai: FirebaseAI
    let kind: Kind
    let cloudModel: String

    public init(ai: FirebaseAI, kind: Kind, cloudModel: String) {
        self.ai = ai
        self.kind = kind
        self.cloudModel = cloudModel
    }

    var provider: any LanguageModelProvider {
        switch kind {
        case .hybrid: .hybridModel(primary: .systemModel(), secondary: .geminiModel(name: cloudModel))
        case .onDeviceOnly: .systemModel()
        case .cloudOnly: .geminiModel(name: cloudModel)
        }
    }

    public func respond(to prompt: String, instructions: String, tools: [any FoundationModels.Tool]) async throws -> InferenceSource {
        let session = ai.generativeModelSession(model: provider, tools: tools, instructions: instructions)
        let r = try await session.respond(to: prompt)
        return inferenceSource(modelVersion: r.rawResponse.modelVersion, fallbackCloudModel: cloudModel)
    }

    public func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        let session = ai.generativeModelSession(model: provider, instructions: instructions)
        let r = try await session.respond(to: prompt, generating: SpanList.self)
        return (r.content.modelSpans, inferenceSource(modelVersion: r.rawResponse.modelVersion, fallbackCloudModel: cloudModel))
    }
}

/// FirebaseOptions from the project's web config (a file outside the repo, see README). The iOS app uses its own
/// GoogleService-Info.plist once it is registered; command-line checks on the Mac use this.
public func firebaseOptions(webConfigJSON data: Data) throws -> FirebaseOptions {
    let cfg = (try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
    guard let appId = cfg["appId"], let sender = cfg["messagingSenderId"] else {
        throw NSError(domain: "HYSFirebase", code: 1, userInfo: [NSLocalizedDescriptionKey: "web config lacks appId or messagingSenderId"])
    }
    let o = FirebaseOptions(googleAppID: appId, gcmSenderID: sender)
    o.apiKey = cfg["apiKey"]
    o.projectID = cfg["projectId"]
    o.storageBucket = cfg["storageBucket"]
    return o
}

/// Configures Firebase. `appCheckDebug` installs the App Check debug provider (development only; the debug
/// token is registered in the Firebase project and kept outside the repository). Must run before
/// any Firebase call.
public func configureFirebase(options: FirebaseOptions? = nil, appCheckDebug: Bool) {
    if appCheckDebug { AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory()) }
    if let options { FirebaseApp.configure(options: options) } else { FirebaseApp.configure() }
}

/// Remote Config defaults, from the code defaults (same keys as remoteconfig.template.json).
public func remoteConfigDefaults() -> [String: String] {
    let d = HYSConfig.default
    let rules = (try? String(decoding: JSONEncoder().encode(d.plausibility), as: UTF8.self)) ?? "{}"
    return [
        HYSConfig.Key.parseMode: d.parseMode.rawValue,
        HYSConfig.Key.cloudModel: d.cloudModel,
        HYSConfig.Key.compareModel: d.compareModel,
        HYSConfig.Key.cloudEnabled: d.cloudEnabled ? "true" : "false",
        HYSConfig.Key.cloudCheckEveryPrice: d.cloudCheckEveryPrice ? "true" : "false",
        HYSConfig.Key.cloudConfidenceThreshold: String(d.cloudConfidenceThreshold),
        HYSConfig.Key.plausibilityRules: rules,
        HYSConfig.Key.cloudTimeoutMs: String(Int((d.cloudTimeout * 1000).rounded())),
        HYSConfig.Key.deviceTimeoutMs: String(Int((d.deviceTimeout * 1000).rounded())),
    ]
}

/// Fetches Remote Config and returns the app config; any failure keeps the defaults (works offline).
public func fetchConfig() async -> (config: HYSConfig, problems: [String]) {
    let rc = RemoteConfig.remoteConfig()
    rc.setDefaults(remoteConfigDefaults() as [String: NSObject])
    var problems: [String] = []
    do { _ = try await rc.fetchAndActivate() } catch { problems.append("fetch: \(error.localizedDescription)") }
    var values: [String: String] = [:]
    for k in remoteConfigDefaults().keys {
        values[k] = rc.configValue(forKey: k).stringValue
    }
    let c = HYSConfig(remoteValues: values, problems: &problems)
    return (c, problems)
}

/// The sentence router wired to Firebase AI Logic (see `SentenceParser.wired`). Sentence text may reach Gemini
/// only while the cloud is switched on in Remote Config, the homeowner's "Check prices in the cloud" switch is
/// on (`checkPricesInCloud`, default `HYSConfig.cloudCheckEveryPrice`) and `cloudAllowed` (network) says yes:
/// then the first pass is the HybridModel (device first) and the cloud pass is Gemini only. Otherwise every
/// pass is AI Logic with the on-device model only.
public func makeSentenceParser(config: HYSConfig, checkPricesInCloud: @escaping @Sendable () -> Bool,
                               cloudAllowed: @escaping @Sendable () -> Bool) -> SentenceParser {
    let m = firebaseSentenceModels(config: config)
    return SentenceParser.wired(config: config, hybrid: m.hybrid, localOnly: m.localOnly, cloud: m.cloud,
                                checkPricesInCloud: checkPricesInCloud, cloudAllowed: cloudAllowed)
}

/// The three AI Logic models the router is wired with (the app wraps them to count calls).
public func firebaseSentenceModels(config: HYSConfig) -> (hybrid: any SentenceModel, localOnly: any SentenceModel, cloud: any SentenceModel) {
    let ai = FirebaseAI.firebaseAI(backend: .googleAI())
    return (FirebaseSentenceModel(ai: ai, kind: .hybrid, cloudModel: config.cloudModel),
            FirebaseSentenceModel(ai: ai, kind: .onDeviceOnly, cloudModel: config.cloudModel),
            FirebaseSentenceModel(ai: ai, kind: .cloudOnly, cloudModel: config.cloudModel))
}

/// Firebase was configured in this process (the app skips it when GoogleService-Info.plist is absent).
public var firebaseIsConfigured: Bool { FirebaseApp.app() != nil }

/// The evening pairing call through Firebase AI Logic, Gemini only (the Web's `ONLY_IN_CLOUD`): the prompt holds
/// item names and units, the answer is JSON `{pairs:[{item, a_id?, b_id?}]}` with the web core's schema.
public struct FirebasePairingModel: PairingModel {
    static let schema = Schema.object(properties: [
        "pairs": .array(items: .object(properties: ["item": .string(), "a_id": .string(), "b_id": .string()],
                                       optionalProperties: ["a_id", "b_id"])),
    ])

    let ai: FirebaseAI
    public let name: String

    public init(ai: FirebaseAI = .firebaseAI(backend: .googleAI()), modelName: String) {
        self.ai = ai
        name = modelName
    }

    public func pairJSON(prompt: String, system: String) async throws -> Data {
        let model = ai.generativeModel(modelName: name,
                                       generationConfig: GenerationConfig(responseMIMEType: "application/json", responseSchema: Self.schema),
                                       systemInstruction: ModelContent(role: "system", parts: system))
        let r = try await model.generateContent(prompt)
        return Data((r.text ?? "").utf8)
    }
}

/// Anonymous sign-in (Firestore paths under users/{uid} need a uid). Returns the uid.
public func signInAnonymously() async throws -> String {
    if let u = Auth.auth().currentUser { return u.uid }
    return try await Auth.auth().signInAnonymously().user.uid
}

/// Walkthrough counters for Firestore `runs/{uuid}` (write-only; no text, no amounts). Field names follow the
/// rules' `validRun` and web/core `RunMeta`.
public struct RunMeta: Sendable, Equatable {
    public var createdAt: Int64
    public var sentencesOnDevice: Int
    public var sentencesToCloud: Int
    public var linesHeard: Int
    public var linesConfirmed: Int
    public var cloudCalls: Int
    public var deviceMsP50: Double?
    public var model: String
    public var parseMode: String

    public init(createdAt: Int64, sentencesOnDevice: Int, sentencesToCloud: Int, linesHeard: Int, linesConfirmed: Int, cloudCalls: Int,
                deviceMsP50: Double?, model: String, parseMode: String) {
        self.createdAt = createdAt
        self.sentencesOnDevice = sentencesOnDevice
        self.sentencesToCloud = sentencesToCloud
        self.linesHeard = linesHeard
        self.linesConfirmed = linesConfirmed
        self.cloudCalls = cloudCalls
        self.deviceMsP50 = deviceMsP50
        self.model = model
        self.parseMode = parseMode
    }
}

/// Writes walkthrough counters to Firestore over REST, with the App Check token (Firestore enforces App Check).
public enum FirestoreRunLog {
    /// Lower-case UUID, as the rules' `isUuid` requires.
    public static func newRunId() -> String { UUID().uuidString.lowercased() }

    /// The REST document: integers as `integerValue` strings, the median as `doubleValue`.
    public static func document(_ m: RunMeta) -> [String: Any] {
        var f: [String: [String: String]] = [
            "created_at": ["integerValue": String(m.createdAt)],
            "sentences_on_device": ["integerValue": String(m.sentencesOnDevice)],
            "sentences_to_cloud": ["integerValue": String(m.sentencesToCloud)],
            "lines_heard": ["integerValue": String(m.linesHeard)],
            "lines_confirmed": ["integerValue": String(m.linesConfirmed)],
            "cloud_calls": ["integerValue": String(m.cloudCalls)],
            "model": ["stringValue": m.model],
            "parse_mode": ["stringValue": m.parseMode],
        ]
        if let p = m.deviceMsP50 { f["device_ms_p50"] = ["doubleValue": String(p)] }
        return ["fields": f]
    }

    /// Creates `runs/{newRunId}`. `withAppCheck: false` sends the same request without the App Check header (a control:
    /// with Firestore App Check enforced it must be refused). Returns the HTTP status (0 when no request was made).
    public static func write(_ m: RunMeta, withAppCheck: Bool = true) async -> (status: Int, detail: String) {
        guard let app = FirebaseApp.app(), let project = app.options.projectID, let key = app.options.apiKey else { return (0, "Firebase not configured") }
        var c = URLComponents(string: "https://firestore.googleapis.com/v1/projects/\(project)/databases/(default)/documents/runs")!
        c.queryItems = [URLQueryItem(name: "documentId", value: newRunId()), URLQueryItem(name: "key", value: key)]
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bundle = Bundle.main.bundleIdentifier { req.setValue(bundle, forHTTPHeaderField: "X-Ios-Bundle-Identifier") }
        if withAppCheck {
            do {
                let t = try await AppCheck.appCheck().token(forcingRefresh: false)
                req.setValue(t.token, forHTTPHeaderField: "X-Firebase-AppCheck")
            } catch {
                return (0, "App Check token: \(error.localizedDescription)")
            }
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: document(m))
        do {
            let (data, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let detail = status == 200 ? "created" : String(decoding: data.prefix(300), as: UTF8.self)
            return (status, detail)
        } catch {
            return (0, error.localizedDescription)
        }
    }
}
