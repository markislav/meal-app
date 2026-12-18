//  SourceComplianceTests.swift
//  kJLogTests — @agent-qa, Sprint 1
//
//  Static guard for CLAUDE.md non-negotiables #1 (kJ only) and #5 (privacy).
//  Scans production sources under kJLog/ (excluding Tests/) on the host
//  filesystem via #filePath. Skips if sources aren't reachable (e.g. on device).

import XCTest

final class SourceComplianceTests: XCTestCase {

    /// kJLog/ — three levels up from kJLog/Tests/kJLogTests/<this file>.
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct SourceFile { let relativePath: String; let text: String }

    private func productionSources() throws -> [SourceFile] {
        let root = appRoot
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("App").path)
                || FileManager.default.fileExists(atPath: root.appendingPathComponent("Core").path) else {
            throw XCTSkip("Production sources not reachable at \(root.path)")
        }
        let exts: Set<String> = ["swift", "plist", "entitlements", "json", "strings", "xcstrings"]
        var files: [SourceFile] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if rel.hasPrefix("Tests/") { continue }
            guard exts.contains(url.pathExtension),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            files.append(SourceFile(relativePath: rel, text: text))
        }
        return files
    }

    private func offendingLines(in file: SourceFile, matching needles: [String]) -> [String] {
        file.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { i, line in
            let l = line.lowercased()
            // Apple's plist DOCTYPE is the one permitted URL.
            if l.contains("apple.com/dtds/") { return nil }
            return needles.contains { l.contains($0) } ? "\(file.relativePath):\(i + 1): \(line)" : nil
        }
    }

    func testNoCaloriesOrKcalConversionAnywhere() throws {
        // Built by concatenation so this file never matches its own needles.
        let needles = ["k" + "cal", "calor" + "ie", "4" + ".184", "kilocalor" + "ie"]
        let hits = try productionSources().flatMap { offendingLines(in: $0, matching: needles) }
        XCTAssertTrue(hits.isEmpty, "kJ-only rule violated:\n" + hits.joined(separator: "\n"))
    }

    func testNoNetworkingOutsideOptInCapture() throws {
        let needles = ["url" + "session", "url" + "request", "http" + "://", "https" + "://",
                       "nw" + "connection", "web" + "socket"]
        let hits = try productionSources()
            .filter { !$0.relativePath.hasPrefix("Features/Capture/") }
            .flatMap { offendingLines(in: $0, matching: needles) }
        XCTAssertTrue(hits.isEmpty, "Network access outside Features/Capture:\n" + hits.joined(separator: "\n"))
    }

    func testHealthKitCodeNeverTouchesNetwork() throws {
        let needles = ["url" + "session", "url" + "request", "http" + "://", "https" + "://"]
        let hits = try productionSources()
            .filter { $0.text.contains("import " + "HealthKit") }
            .flatMap { offendingLines(in: $0, matching: needles) }
        XCTAssertTrue(hits.isEmpty, "HealthKit file references networking:\n" + hits.joined(separator: "\n"))
    }

    func testNoThirdPartyAnalyticsSDKs() throws {
        let needles = ["import fire" + "base", "import seg" + "ment", "import mix" + "panel",
                       "import amp" + "litude", "import sen" + "try", "import crash" + "lytics",
                       "import app" + "center", "import data" + "dog"]
        let hits = try productionSources().flatMap { offendingLines(in: $0, matching: needles) }
        XCTAssertTrue(hits.isEmpty, "Third-party analytics found:\n" + hits.joined(separator: "\n"))
    }
}
