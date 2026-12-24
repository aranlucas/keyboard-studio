import AppKit
import Foundation
@testable import KeyboardCore
@testable import KeyboardStudio
import SwiftUI
import Testing

/// Draws the app's real pages offscreen against a pretend keyboard, for looking at a change.
/// Runs only when `STUDIO_PREVIEWS` names an output folder. It never draws `ContentView`:
/// that view starts the global hot keys and reads the user's Codex activity.
private let previewFolder = ProcessInfo.processInfo.environment["STUDIO_PREVIEWS"]

@Test(.enabled(if: previewFolder != nil)) @MainActor
func drawPages() async throws {
    let folder = try URL(fileURLWithPath: #require(previewFolder))
    NSApplication.shared.setActivationPolicy(.prohibited)
    let transport = SwappableHID()
    let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)

    func draw(_ name: String, _ page: some View) async throws {
        let view = NSHostingView(rootView: page.frame(width: 980, height: 900).background(Color(nsColor: .windowBackgroundColor)))
        view.frame = NSRect(x: 0, y: 0, width: 980, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        try await Task.sleep(for: .milliseconds(300))
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("\(name).png"))
        print("\(name): device=\(model.deviceMessage) | page=\(model.configurationMessage)")
    }

    await model.refreshDevice()
    try await draw("lighting", LightingStudioView(model: model))
    try await draw("macros", MacrosStudioView(model: model))
    try await draw("scripts", ScriptsStudioView(model: model))
    try await draw("backups", BackupStudioView(model: model))
    try await draw("hyperdeck", HyperdeckStudioView(controller: model.hyperdeck))

    model.editableDeviceName = "Desk pad"
    await model.saveDeviceName()
    await model.refreshDevice()
    try await draw("device-renamed", DeviceSettingsStudioView(model: model))

    transport.nameRead.withLock { $0 = .reject }
    await model.refreshDevice()
    try await draw("backups-partial-read", BackupStudioView(model: model))

    transport.serial.withLock { $0 = nil }
    await model.refreshDevice()
    try await draw("device-unplugged", DeviceSettingsStudioView(model: model))
}
