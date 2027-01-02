import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Standalone receiver used by GIFDeliveryTests. It waits for a real ⌘V delivered with
// CGEvent.postToPid, inspects the general pasteboard, and writes a JSON report before exiting.

enum GIFProbe {
    static func frames(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier,
              CGImageSourceGetCount(source) >= 2,
              CGImageSourceCreateImageAtIndex(source, 1, nil) != nil else { return 0 }
        return CGImageSourceGetCount(source)
    }
}

@MainActor
final class ReceiverView: NSView {
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let text = "MojiDeck Paste Receiver" as NSString
        text.draw(at: NSPoint(x: 24, y: bounds.midY - 8),
                  withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
                                   .foregroundColor: NSColor.labelColor])
    }

    @objc func paste(_ sender: Any?) {
        (NSApp.delegate as? ReceiverDelegate)?.capture()
    }
}

@MainActor
final class ReceiverDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var monitor: Any?
    private var triggerTask: Task<Void, Never>?
    private var finished = false
    private let resultURL: URL
    private let readyURL: URL
    private let triggerURL: URL

    init(resultPath: String) {
        resultURL = URL(fileURLWithPath: resultPath)
        readyURL = URL(fileURLWithPath: resultPath + ".ready")
        triggerURL = URL(fileURLWithPath: resultPath + ".trigger")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 360, height: 120)
        let view = ReceiverView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "MojiDeck Paste Receiver"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window

        let main = NSMenu()
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Edit")
        let paste = NSMenuItem(title: "Paste", action: #selector(ReceiverView.paste(_:)), keyEquivalent: "v")
        paste.target = view
        submenu.addItem(paste)
        edit.submenu = submenu
        main.addItem(edit)
        NSApp.mainMenu = main

        window.makeFirstResponder(view)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "v" {
                self?.capture()
                return nil
            }
            return event
        }
        try? Data("ready".utf8).write(to: readyURL, options: .atomic)
        // Tests running without Accessibility permission trigger a read instead of a real ⌘V.
        // An authorized sender posts the key event and this trigger is never created.
        triggerTask = Task { [weak self] in
            for _ in 0..<400 {
                if FileManager.default.fileExists(atPath: self?.triggerURL.path ?? "") {
                    self?.capture()
                    return
                }
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    func capture() {
        guard !finished else { return }
        finished = true

        let board = NSPasteboard.general
        let items = board.pasteboardItems ?? []
        let gifType = NSPasteboard.PasteboardType(UTType.gif.identifier)
        var record: [String: Any] = [:]
        record["itemCount"] = items.count
        record["itemTypes"] = items.map { $0.types.map(\.rawValue) }
        record["boardTypes"] = (board.types ?? []).map(\.rawValue)

        let fileURLString = items.lazy.compactMap { $0.string(forType: .fileURL) }.first
        record["fileURL"] = fileURLString ?? ""
        var fileFrames = 0
        var fileBytes = 0
        var fileExtension = ""
        if let fileURLString, let url = URL(string: fileURLString), url.isFileURL {
            fileExtension = url.pathExtension
            if let data = try? Data(contentsOf: url) {
                fileBytes = data.count
                fileFrames = GIFProbe.frames(data)
            }
        }
        record["fileExists"] = fileBytes > 0
        record["fileExtension"] = fileExtension
        record["fileFrames"] = fileFrames
        record["fileBytes"] = fileBytes

        if let data = items.lazy.compactMap({ $0.data(forType: gifType) }).first {
            record["gifDataPresent"] = true
            record["gifDataFrames"] = GIFProbe.frames(data)
            record["gifDataBytes"] = data.count
        } else {
            record["gifDataPresent"] = false
            record["gifDataFrames"] = 0
            record["gifDataBytes"] = 0
        }
        record["hasPNG"] = items.contains { $0.data(forType: .png) != nil }
        record["hasTIFF"] = items.contains { $0.data(forType: .tiff) != nil }

        let urls = board.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        record["readURLCount"] = urls.count
        record["readURLPath"] = urls.first?.path ?? ""

        let data = (try? JSONSerialization.data(withJSONObject: record,
                                                options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: resultURL, options: .atomic)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.terminate(nil)
        }
    }
}

@main
enum PasteReceiverMain {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            fputs("usage: PasteReceiver <result.json>\n", stderr)
            exit(2)
        }
        let app = NSApplication.shared
        let delegate = ReceiverDelegate(resultPath: arguments[1])
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
