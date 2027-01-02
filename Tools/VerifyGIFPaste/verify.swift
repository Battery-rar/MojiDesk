import AppKit
import ImageIO
import UniformTypeIdentifiers

// Runs from a terminal process with Accessibility permission and exercises the production
// MediaPayload/PasteService/GIFPolicy code against a separate receiver app with a real ⌘V.
// It covers allow-list and block-list modes plus both GIF delivery profiles.

@main
@MainActor
enum VerifyGIFPaste {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let receiverID = "local.mojideck.PasteReceiver"

    static func main() async {
        do {
            try await run()
            print("VERIFY_OK")
        } catch {
            fputs("VERIFY_FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() async throws {
        guard CommandLine.arguments.count >= 2 else {
            throw Failure(description: "usage: verify_gif_paste <Receiver.app>")
        }
        guard PasteService.authorized else {
            throw Failure(description: "run from a terminal with Accessibility and post-event permission")
        }
        let receiverApp = URL(fileURLWithPath: CommandLine.arguments[1])
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("MojiDeckVerify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let source = try makePNG(at: work.appendingPathComponent("source.png"))
        let clipboard = work.appendingPathComponent("clipboard", isDirectory: true)
        let whitelist = try makeDefaults(force: false, apps: [receiverID: "Receiver"])
        let blacklist = try makeDefaults(force: true, apps: ["local.mojideck.Exempt": "Exempt"])
        defer {
            for name in [whitelist.name, blacklist.name] { UserDefaults.standard.removePersistentDomain(forName: name) }
        }

        let scenarios: [(String, UserDefaults, GIFDelivery)] = [
            ("whitelist-fileAndData", whitelist.defaults, .fileAndData),
            ("blacklist-fileAndData", blacklist.defaults, .fileAndData),
            ("whitelist-fileOnly", whitelist.defaults, .fileOnly)
        ]
        var rows: [[String: Any]] = []
        for (name, defaults, delivery) in scenarios {
            let force = GIFPolicy.enabled(for: receiverID, defaults: defaults)
            guard force else { throw Failure(description: "\(name): policy did not force GIF") }
            let resultURL = work.appendingPathComponent(name + ".json")
            let receiver = try await launchReceiver(receiverApp, resultURL: resultURL)
            let payload = try await MediaPayload.prepare(source, mode: .automatic, forceGIF: force,
                delivery: delivery, clipboardDirectory: clipboard)
            let paste = PasteService()
            let outcome = paste.send(payload, target: receiver, restore: true)
            guard outcome == .posted else {
                throw Failure(description: "\(name): expected .posted, got \(outcome)")
            }
            let report = try await readReport(resultURL)
            paste.restoreIfUnchanged()
            try validate(report, delivery: delivery, name: name)
            receiver.terminate()
            for _ in 0..<100 where !receiver.isTerminated {
                try await Task.sleep(for: .milliseconds(20))
            }
            var row = report
            row["scenario"] = name
            row["outcome"] = "posted"
            row["delivery"] = delivery == .fileOnly ? "fileOnly" : "fileAndData"
            rows.append(row)
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    static func makeDefaults(force: Bool, apps: [String: String]) throws -> (name: String, defaults: UserDefaults) {
        let name = "MojiDeckVerify-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            throw Failure(description: "cannot create defaults suite")
        }
        defaults.set(force, forKey: GIFPolicy.defaultKey)
        defaults.set(try JSONEncoder().encode(apps), forKey: GIFPolicy.appsKey)
        return (name, defaults)
    }

    static func launchReceiver(_ appURL: URL, resultURL: URL) async throws -> NSRunningApplication {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: receiverID) {
            running.forceTerminate()
        }
        try? FileManager.default.removeItem(at: resultURL)
        try? FileManager.default.removeItem(atPath: resultURL.path + ".ready")
        try? FileManager.default.removeItem(atPath: resultURL.path + ".trigger")
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "-a", appURL.path, "--args", resultURL.path]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { throw Failure(description: "open receiver failed") }
        let readyURL = URL(fileURLWithPath: resultURL.path + ".ready")
        for _ in 0..<400 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: receiverID).first,
               FileManager.default.fileExists(atPath: readyURL.path),
               NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                return app
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "receiver did not become frontmost")
    }

    static func readReport(_ url: URL) async throws -> [String: Any] {
        for _ in 0..<240 {
            if let data = try? Data(contentsOf: url),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return object
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "receiver did not write a report for \(url.lastPathComponent)")
    }

    static func validate(_ report: [String: Any], delivery: GIFDelivery, name: String) throws {
        guard report["itemCount"] as? Int == 1 else { throw Failure(description: "\(name): expected one pasteboard item") }
        let itemTypes = report["itemTypes"] as? [[String]] ?? []
        guard itemTypes.count == 1 else { throw Failure(description: "\(name): missing item types") }
        let types = itemTypes[0]
        guard types.contains("public.file-url") else { throw Failure(description: "\(name): missing file URL") }
        guard report["fileExtension"] as? String == "gif", report["fileFrames"] as? Int == 2 else {
            throw Failure(description: "\(name): file URL is not a 2-frame GIF")
        }
        guard report["hasPNG"] as? Bool == false, report["hasTIFF"] as? Bool == false else {
            throw Failure(description: "\(name): static fallback was advertised")
        }
        if delivery == .fileOnly {
            guard types == ["public.file-url"] else { throw Failure(description: "\(name): fileOnly advertised \(types)") }
            guard report["gifDataPresent"] as? Bool == false else {
                throw Failure(description: "\(name): fileOnly advertised GIF data")
            }
        } else {
            guard types.contains("com.compuserve.gif"), report["gifDataFrames"] as? Int == 2 else {
                throw Failure(description: "\(name): GIF data representation missing or invalid")
            }
        }
    }

    static func makePNG(at url: URL) throws -> MediaFile {
        let width = 96, height = 96
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure(description: "cannot create image context")
        }
        canvas.setFillColor(red: 0.95, green: 0.45, blue: 0.25, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.setFillColor(red: 1, green: 0.92, blue: 0.45, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: 18, y: 18, width: 60, height: 60))
        guard let image = canvas.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL,
            UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(description: "cannot create PNG")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure(description: "cannot write PNG") }
        let data = try Data(contentsOf: url)
        return MediaFile(id: UUID().uuidString, url: url, kind: .png,
                         hash: String(repeating: "b", count: 64), bytes: data.count, frames: 1)
    }
}
