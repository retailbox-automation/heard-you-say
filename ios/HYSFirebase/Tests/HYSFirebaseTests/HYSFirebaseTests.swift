import Foundation
import Testing
import HYSCore
import HYSTools
@testable import HYSFirebase

@Suite("Firebase glue — who answered, Remote Config defaults, web config")
struct HYSFirebaseTests {
    @Test func appleModelVersionMeansOnDevice() {
        #expect(inferenceSource(modelVersion: "apple-foundation-models-system-language-model", fallbackCloudModel: "m") == .device)
    }

    @Test func geminiModelVersionMeansCloud() {
        #expect(inferenceSource(modelVersion: "gemini-3.5-flash-lite", fallbackCloudModel: "m") == .cloud("gemini-3.5-flash-lite"))
    }

    @Test func missingModelVersionUsesTheConfiguredCloudModel() {
        #expect(inferenceSource(modelVersion: nil, fallbackCloudModel: "gemini-3.8-flash") == .cloud("gemini-3.8-flash"))
    }

    @Test func remoteConfigDefaultsComeFromTheCodeDefaults() throws {
        let d = remoteConfigDefaults()
        var problems: [String] = []
        let back = HYSConfig(remoteValues: d, problems: &problems)
        #expect(problems.isEmpty)
        #expect(back == HYSConfig.default)
        #expect(Set(d.keys) == [HYSConfig.Key.parseMode, HYSConfig.Key.cloudModel, HYSConfig.Key.compareModel, HYSConfig.Key.cloudEnabled,
                                HYSConfig.Key.cloudCheckEveryPrice, HYSConfig.Key.cloudConfidenceThreshold, HYSConfig.Key.plausibilityRules,
                                HYSConfig.Key.cloudTimeoutMs, HYSConfig.Key.deviceTimeoutMs])
    }

    @Test func webConfigBecomesFirebaseOptions() throws {
        let json = #"{"projectId":"p","appId":"1:2:web:3","apiKey":"k","messagingSenderId":"2","storageBucket":"b"}"#
        let o = try firebaseOptions(webConfigJSON: Data(json.utf8))
        #expect(o.googleAppID == "1:2:web:3")
        #expect(o.gcmSenderID == "2")
        #expect(o.projectID == "p")
        #expect(o.apiKey == "k")
    }

    @Test func runMetadataHasExactlyTheFieldsAndTypesTheRulesAllow() throws {
        let m = RunMeta(createdAt: 1_764_000_000_000, sentencesOnDevice: 12, sentencesToCloud: 0, linesHeard: 7, linesConfirmed: 0,
                        cloudCalls: 0, deviceMsP50: 2350.5, model: "gemini-3.5-flash-lite", parseMode: "tools_span")
        let fields = try #require(FirestoreRunLog.document(m)["fields"] as? [String: [String: String]])
        #expect(Set(fields.keys) == ["created_at", "sentences_on_device", "sentences_to_cloud", "lines_heard", "lines_confirmed",
                                     "cloud_calls", "device_ms_p50", "model", "parse_mode"])
        #expect(fields["created_at"] == ["integerValue": "1764000000000"])
        #expect(fields["sentences_on_device"] == ["integerValue": "12"])
        #expect(fields["device_ms_p50"] == ["doubleValue": "2350.5"])
        #expect(fields["parse_mode"] == ["stringValue": "tools_span"])
        let noP50 = RunMeta(createdAt: 1, sentencesOnDevice: 0, sentencesToCloud: 0, linesHeard: 0, linesConfirmed: 0, cloudCalls: 0,
                            deviceMsP50: nil, model: "m", parseMode: "tools_span")
        #expect((FirestoreRunLog.document(noP50)["fields"] as? [String: Any])?["device_ms_p50"] == nil)
    }

    @Test func runIdsAreLowercaseUuidsAsTheRulesRequire() {
        let id = FirestoreRunLog.newRunId()
        #expect(id.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/) != nil)
    }

    @Test func thePairingCallAsksForTheSameResponseSchemaAsTheWebCore() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()  // HYSFirebase
            .deletingLastPathComponent().deletingLastPathComponent()  // repo root
            .appendingPathComponent("shared/fixtures/compare.json")
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(FirebasePairingModel.schema))
        #expect(normalizedSchema(encoded) == normalizedSchema(fixture["schema"]!))
    }
}

/// Schema JSON with the type names lower-cased, `required` sorted and `nullable: false` dropped
/// (the two SDKs spell the same schema slightly differently).
private func normalizedSchema(_ v: Any) -> NSObject {
    if let d = v as? [String: Any] {
        var out: [String: NSObject] = [:]
        for (k, x) in d {
            if k == "nullable", (x as? Bool) == false { continue }
            if k == "type", let t = x as? String { out[k] = t.lowercased() as NSString; continue }
            if k == "required", let r = x as? [String] { out[k] = r.sorted() as NSArray; continue }
            out[k] = normalizedSchema(x)
        }
        return out as NSDictionary
    }
    if let a = v as? [Any] { return a.map(normalizedSchema) as NSArray }
    return v as? NSObject ?? NSNull()
}

