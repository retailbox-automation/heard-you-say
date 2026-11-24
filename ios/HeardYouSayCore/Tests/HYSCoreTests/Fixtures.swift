import Foundation

/// Shared fixtures live at the repository root (shared/fixtures) so the Swift and TypeScript
/// test suites read the very same cases.
enum Fixtures {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // HYSCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // HeardYouSayCore
        .deletingLastPathComponent()  // ios
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("shared/fixtures")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name))
    }

    static func jsonl(_ name: String) throws -> [[String: Any]] {
        let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        return try text.split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
    }
}
