import Foundation
import Testing
@testable import HYSCore

private func line(_ item: String, _ price: Double, material: Bool? = nil) -> LineItem {
    LineItem(item: item, scope: nil, qty: nil, unit: .lump, price: price, includesMaterial: material, confidence: 1, sentenceId: "s", checked: true)
}

@Suite("Checklist — what a complete bid must cover, and what to ask now")
struct ChecklistTests {
    @Test func linesCoverMatchingItemsByAlias() {
        var c = Checklist.bathroomFallback
        c.cover(with: [line("Vanity and top", 4200), line("demo and haul-away", 900)])
        #expect(c.item("vanity")?.covered == true)
        #expect(c.item("demo")?.covered == true)
        #expect(c.item("haul-away")?.covered == true)
        #expect(c.item("permit")?.covered == false)
    }

    @Test func tickMarksOwnerItemsAsHandled() {
        var c = Checklist.bathroomFallback
        #expect(c.tick(item: "Permit", status: .owner) == true)
        #expect(c.item("permit")?.owner == true)
        #expect(c.tick(item: "solar panels", status: .owner) == false)
    }

    @Test func askNowListsRequiredGapsAndUnknownMaterial() {
        var c = Checklist(items: [
            ChecklistItem(item: "tile", aliases: ["tile"], required: true, materialMatters: true),
            ChecklistItem(item: "permit", aliases: ["permit"], required: true),
            ChecklistItem(item: "paint", aliases: ["paint"], required: false),
        ])
        let lines = [line("floor tile", 1800)]
        c.cover(with: lines)
        let asks = c.askNow(lines: lines).map(\.question)
        #expect(asks == ["Tile: is material included?", "Permit: is it in the price?"])
    }

    @Test func ownerItemsAreNotAskedAgain() {
        var c = Checklist(items: [ChecklistItem(item: "permit", aliases: ["permit"], required: true)])
        _ = c.tick(item: "permit", status: .owner)
        #expect(c.askNow(lines: []).isEmpty)
    }

    @Test func fallbackChecklistHasNineItems() {
        #expect(Checklist.bathroomFallback.items.count == 9)
    }
}

@Suite("HYSConfig — Remote Config values with defaults in code")
struct ConfigTests {
    @Test func defaultsAreUsableWithoutRemoteConfig() {
        let c = HYSConfig.default
        #expect(c.cloudModel == "gemini-3.5-flash-lite")
        #expect(c.compareModel == "gemini-3.5-flash-lite")
        #expect(c.cloudConfidenceThreshold == 0.6)
        #expect(c.cloudEnabled)
    }

    @Test func onDeviceParsingDefaultsToToolsWithPriceWords() {
        // A4 of the core measurement: our tools, the price as words, the number computed by code.
        #expect(HYSConfig.default.parseMode == .toolsSpan)
    }

    @Test func checkingEveryPriceInTheCloudIsOnByDefault() {
        // Owner's decision 25.11.2026: the cloud price check is on, with the homeowner's switch to turn it off.
        #expect(HYSConfig.default.cloudCheckEveryPrice == true)
    }

    @Test func checkingEveryPriceInTheCloudCanBeSwitchedOffRemotely() throws {
        #expect(try HYSConfig(remoteValues: ["cloud_check_every_price": "false"]).cloudCheckEveryPrice == false)
        #expect(try HYSConfig(remoteValues: ["cloud_check_every_price": "true"]).cloudCheckEveryPrice)
    }

    @Test func modelCallsHaveTimeoutsFromRemoteConfig() throws {
        #expect(HYSConfig.default.cloudTimeout == 8)
        #expect(HYSConfig.default.deviceTimeout == 20)
        let c = try HYSConfig(remoteValues: ["cloud_timeout_ms": "5000", "device_timeout_ms": "15000"])
        #expect(c.cloudTimeout == 5)
        #expect(c.deviceTimeout == 15)
        var problems: [String] = []
        _ = HYSConfig(remoteValues: ["cloud_timeout_ms": "0", "device_timeout_ms": "soon"], problems: &problems)
        #expect(problems.sorted() == ["cloud_timeout_ms", "device_timeout_ms"])
    }

    @Test func anUnreadableCheckEveryPriceSwitchStaysOff() {
        var problems: [String] = []
        let c = HYSConfig(remoteValues: ["cloud_check_every_price": "yes"], problems: &problems)
        #expect(!c.cloudCheckEveryPrice)
        #expect(problems == ["cloud_check_every_price"])
    }

    @Test func remoteValuesOverrideDefaults() throws {
        let c = try HYSConfig(remoteValues: [
            "cloud_model": "gemini-3.8-flash",
            "cloud_confidence_threshold": "0.75",
            "cloud_enabled": "false",
            "parse_mode": "generable_span",
            "plausibility_rules": #"{"ft":{"min":1,"max":90},"sq ft":{"min":0.5,"max":150},"each":{"min":1,"max":20000},"hour":{"min":15,"max":300},"lump":{"min":0,"max":250000},"items":{}}"#,
        ])
        #expect(c.cloudModel == "gemini-3.8-flash")
        #expect(c.cloudConfidenceThreshold == 0.75)
        #expect(!c.cloudEnabled)
        #expect(c.parseMode == .generableSpan)
        #expect(c.plausibility.ranges[.ft] == PriceRange(min: 1, max: 90))
    }

    @Test func unknownOrBrokenValuesFallBackToDefaultsAndAreReported() throws {
        var problems: [String] = []
        let c = HYSConfig(remoteValues: ["cloud_confidence_threshold": "lots", "parse_mode": "magic", "unknown_key": "1"], problems: &problems)
        #expect(c.cloudConfidenceThreshold == HYSConfig.default.cloudConfidenceThreshold)
        #expect(c.parseMode == HYSConfig.default.parseMode)
        #expect(problems.sorted() == ["cloud_confidence_threshold", "parse_mode"])
    }

    @Test func anUnreadableCloudSwitchTurnsTheCloudOff() {
        var problems: [String] = []
        let c = HYSConfig(remoteValues: ["cloud_enabled": "0"], problems: &problems)
        #expect(!c.cloudEnabled)
        #expect(problems == ["cloud_enabled"])
    }

    @Test func templateFileMatchesCodeDefaults() throws {
        // remoteconfig.template.json at the repo root is what gets published; its defaults must equal the code's.
        let url = Fixtures.root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("remoteconfig.template.json")
        let t = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let params = t["parameters"] as! [String: [String: Any]]
        var values: [String: String] = [:]
        for (k, v) in params { values[k] = (v["defaultValue"] as! [String: Any])["value"] as? String }
        var problems: [String] = []
        let fromTemplate = HYSConfig(remoteValues: values, problems: &problems)
        #expect(problems.isEmpty)
        #expect(fromTemplate == HYSConfig.default)
    }
}
