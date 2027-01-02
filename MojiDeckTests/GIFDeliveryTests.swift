import AppKit
import XCTest
@testable import MojiDeck

@MainActor
final class GIFDeliveryTests: XCTestCase {
    private let receiverID = "local.mojideck.PasteReceiver"

    func testForceGIFWorksInWhitelistAndBlacklist() async throws {
        let f = try MediaFixture(self)
        let receiverApp = try buildReceiver()
        let file = try await f.imported(.png)
        let clipboard = f.folder.appendingPathComponent("clipboard", isDirectory: true)

        // Allow-list: only listed apps are forced.
        var defaults = try makeDefaults()
        defaults.set(false, forKey: GIFPolicy.defaultKey)
        defaults.set(try JSONEncoder().encode([receiverID: "Receiver"]), forKey: GIFPolicy.appsKey)
        try await verifySend(file: file, receiverApp: receiverApp,
                             forceGIF: GIFPolicy.enabled(for: receiverID, defaults: defaults),
                             delivery: .fileAndData, clipboard: clipboard, expectGIFData: true)

        // Block-list: every app except the listed exemptions is forced.
        defaults = try makeDefaults()
        defaults.set(true, forKey: GIFPolicy.defaultKey)
        defaults.set(try JSONEncoder().encode(["local.mojideck.Exempt": "Exempt"]), forKey: GIFPolicy.appsKey)
        try await verifySend(file: file, receiverApp: receiverApp,
                             forceGIF: GIFPolicy.enabled(for: receiverID, defaults: defaults),
                             delivery: .fileAndData, clipboard: clipboard, expectGIFData: true)

        // The single-file profile keeps only the sandbox-scoped .gif URL.
        try await verifySend(file: file, receiverApp: receiverApp,
                             forceGIF: true, delivery: .fileOnly, clipboard: clipboard, expectGIFData: false)
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "MojiDeckGIFDelivery-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func verifySend(file: MediaFile, receiverApp: URL,
                            forceGIF: Bool, delivery: GIFDelivery, clipboard: URL,
                            expectGIFData: Bool) async throws {
        XCTAssertTrue(forceGIF, "Policy should force GIF for this mode")
        let resultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MojiDeckReceiver-\(UUID().uuidString).json")
        let readyURL = URL(fileURLWithPath: resultURL.path + ".ready")
        let triggerURL = URL(fileURLWithPath: resultURL.path + ".trigger")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: resultURL)
            try? FileManager.default.removeItem(at: readyURL)
            try? FileManager.default.removeItem(at: triggerURL)
        }
        let receiver = try await launchReceiver(receiverApp, resultURL: resultURL, readyURL: readyURL)
        defer { receiver.terminate() }
        XCTAssertEqual(receiver.bundleIdentifier, receiverID)

        let payload = try await MediaPayload.prepare(file, mode: .automatic, forceGIF: forceGIF,
            delivery: delivery, clipboardDirectory: clipboard)
        let paste = PasteService()
        let outcome = paste.send(payload, target: receiver, restore: true)
        XCTAssertNotEqual(outcome, .failed)
        defer { paste.restoreIfUnchanged() }
        // Without Accessibility permission the service copies and reports `.copied`; an
        // authorized run posts ⌘V and reports `.posted`. Either way the receiver reads the
        // exact pasteboard written for this target profile.
        if outcome == .copied {
            try Data("go".utf8).write(to: triggerURL, options: .atomic)
        }

        for _ in 0..<200 where !FileManager.default.fileExists(atPath: resultURL.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        if !FileManager.default.fileExists(atPath: resultURL.path) && outcome == .posted {
            // Event delivery can race the local monitor; fall back to the trigger path.
            try? Data("go".utf8).write(to: triggerURL, options: .atomic)
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: resultURL.path) {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        let data = try Data(contentsOf: resultURL)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(report["itemCount"] as? Int, 1)
        let itemTypes = try XCTUnwrap(report["itemTypes"] as? [[String]])
        XCTAssertEqual(itemTypes.count, 1)
        let types = itemTypes[0]
        XCTAssertTrue(types.contains("public.file-url"), "\(types)")
        XCTAssertEqual(report["fileExtension"] as? String, "gif")
        XCTAssertEqual(report["fileExists"] as? Bool, true)
        XCTAssertEqual(report["fileFrames"] as? Int, 2)
        XCTAssertEqual(report["hasPNG"] as? Bool, false)
        XCTAssertEqual(report["hasTIFF"] as? Bool, false)
        XCTAssertEqual(report["readURLCount"] as? Int, 1)
        if expectGIFData {
            XCTAssertTrue(types.contains("com.compuserve.gif"), "\(types)")
            XCTAssertEqual(report["gifDataPresent"] as? Bool, true)
            XCTAssertEqual(report["gifDataFrames"] as? Int, 2)
            XCTAssertEqual(report["gifDataBytes"] as? Int, report["fileBytes"] as? Int)
        } else {
            XCTAssertEqual(types, ["public.file-url"])
            XCTAssertEqual(report["gifDataPresent"] as? Bool, false)
        }
        for _ in 0..<100 where !receiver.isTerminated {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func launchReceiver(_ appURL: URL, resultURL: URL, readyURL: URL) async throws -> NSRunningApplication {
        // Make sure stale copies are gone before `open -n` starts a new one.
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: receiverID) {
            running.terminate()
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "-a", appURL.path, "--args", resultURL.path]
        try open.run()
        open.waitUntilExit()
        XCTAssertEqual(open.terminationStatus, 0)
        for _ in 0..<400 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: receiverID).first,
               FileManager.default.fileExists(atPath: readyURL.path),
               NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                return app
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Receiver did not become frontmost (frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil"))")
        throw NSError(domain: "GIFDeliveryTests", code: 1)
    }

    private func buildReceiver() throws -> URL {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = root.appendingPathComponent("Tools/PasteReceiver/PasteReceiver.swift")
        let build = FileManager.default.temporaryDirectory.appendingPathComponent("MojiDeckReceiverApp-\(UUID().uuidString)")
        let app = build.appendingPathComponent("PasteReceiver.app")
        let contents = app.appendingPathComponent("Contents")
        let macos = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: build) }
        let binary = macos.appendingPathComponent("PasteReceiver")

        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compile.arguments = ["swiftc", "-O", "-parse-as-library", "-framework", "AppKit",
                             "-framework", "ImageIO", "-framework", "UniformTypeIdentifiers",
                             source.path, "-o", binary.path]
        let errors = Pipe()
        compile.standardError = errors
        compile.standardOutput = Pipe()
        try compile.run()
        compile.waitUntilExit()
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(compile.terminationStatus, 0, message)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>\(receiverID)</string>
          <key>CFBundleExecutable</key><string>PasteReceiver</string>
          <key>CFBundleName</key><string>PasteReceiver</string>
          <key>CFBundleDisplayName</key><string>PasteReceiver</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>CFBundleShortVersionString</key><string>1.0</string>
          <key>CFBundleVersion</key><string>1</string>
          <key>LSMinimumSystemVersion</key><string>14.0</string>
          <key>NSHighResolutionCapable</key><true/>
          <key>NSPrincipalClass</key><string>NSApplication</string>
        </dict></plist>
        """
        try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--timestamp=none", app.path]
        sign.standardError = Pipe()
        sign.standardOutput = Pipe()
        try? sign.run()
        sign.waitUntilExit()
        return app
    }
}
