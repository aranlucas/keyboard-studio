import AppKit
import Foundation
@testable import KeyboardCore
@testable import KeyboardStudio
import SwiftUI
import Testing

/// Not a test of its own: the verify skill's way to use the app's real pages with a pretend
/// keyboard. Runs only when `STUDIO_STEPS` names a file with one step per line, and draws into the
/// folder `STUDIO_OUT`. It never draws `ContentView` or calls `start()`: those start the global hot
/// keys and read the user's Codex activity.
private let stepsFile = ProcessInfo.processInfo.environment["STUDIO_STEPS"]

@MainActor
private struct Studio {
    let transport = SwappableHID(isFullPad: true)
    let model: AppModel
    let folder: URL
    var page = "device"
    var window: NSWindow?

    init(folder: URL) {
        self.folder = folder
        // The app stores this setting when it is missing, and preferences ignore a temporary HOME.
        UserDefaults.standard.register(defaults: [StudioPreferences.statusLampEnabledKey: StudioPreferences.defaultStatusLampEnabled])
        model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
    }

    /// The page's first text field. Typing goes through its editor, as it does from a keyboard.
    var field: NSTextField? {
        func find(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return window?.contentView.flatMap(find)
    }

    mutating func open(_ name: String) throws {
        let views: [String: AnyView] = [
            "lighting": AnyView(LightingStudioView(model: model)),
            "text": AnyView(MacrosStudioView(model: model)),
            "scripts": AnyView(ScriptsStudioView(model: model)),
            "device": AnyView(DeviceSettingsStudioView(model: model)),
            "backups": AnyView(BackupStudioView(model: model)),
            "hyperdeck": AnyView(HyperdeckStudioView(controller: model.hyperdeck)),
        ]
        let size = NSRect(x: 0, y: 0, width: 980, height: 900)
        let content = try #require(views[name], "unknown page \(name)")
        let view = NSHostingView(rootView: content.frame(width: 980, height: 900).background(Color(nsColor: .windowBackgroundColor)))
        view.frame = size
        let window = NSWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        (self.page, self.window) = (name, window)
    }

    func type(_ text: String) throws {
        let field = try #require(field, "no text field on \(page)")
        try #require(window?.makeFirstResponder(field) == true)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func save() async throws {
        switch page {
        case "device": await model.saveDeviceName()
        case "text": await model.saveStrings()
        case "lighting": await model.saveLighting()
        case "scripts": await model.saveScripts()
        default: Issue.record("nothing to save on \(page)")
        }
    }

    func pad(_ state: String) {
        switch state {
        case "unplugged": transport.serial.withLock { $0 = nil }
        case "denied": transport.access.withLock { $0 = .denied }
        case "allowed": transport.access.withLock { $0 = .granted }
        case "rejects-name": transport.nameRead.withLock { $0 = .reject }
        case "cut-script-name": transport.scriptNames.withLock { $0[1] = [UInt8](repeating: 0x61, count: 31) + [0xC3] }
        case "answers": transport.nameRead.withLock { $0 = .success }
        default: transport.serial.withLock { $0 = state }
        }
    }

    func draw(_ name: String) throws {
        let view = try #require(window?.contentView, "open a page first")
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    /// What the page shows, and the name that is on the keyboard.
    var state: String {
        let units = transport.nameBytes.withLock { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        }
        let onPad = String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
        return "device=\(model.deviceMessage) | page=\(model.configurationMessage) | field=\(field?.stringValue ?? "none")"
            + " | usable=\(model.canUseDevice) | name on pad=\(onPad) | palettes=\(model.colorTables.count)"
            + " | scripts=\(model.scriptSlots.map(\.name))"
    }
}

@Test(.enabled(if: stepsFile != nil)) @MainActor
func studioByHand() async throws {
    let environment = ProcessInfo.processInfo.environment
    let steps = try String(contentsOfFile: #require(stepsFile), encoding: .utf8)
    NSApplication.shared.setActivationPolicy(.prohibited)
    var studio = Studio(folder: URL(fileURLWithPath: try #require(environment["STUDIO_OUT"])))
    await studio.model.refreshDevice()
    for step in steps.split(separator: "\n") {
        let words = step.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = words.count > 1 ? words[1] : ""
        switch words[0] {
        case "page": try studio.open(rest)
        case "type": try studio.type(rest)
        case "save": try await studio.save()
        case "refresh": await studio.model.refreshDevice()
        case "activate": await studio.model.refreshDevicePresence()
        case "pad": studio.pad(rest)
        case "export":
            studio.model.exportBackup(starting: rest == "starting") { _ in
                studio.folder.appendingPathComponent("backup\(rest.isEmpty ? "" : "-" + rest).json")
            }
        case "draw": try studio.draw(rest)
        default: Issue.record("unknown step \(step)")
        }
        // SwiftUI updates its fields on a later turn of the main loop.
        try await Task.sleep(for: .milliseconds(300))
        print("\(step): \(studio.state)")
    }
}
