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
}
