import Foundation
import os
import SwiftUI
import Testing
@testable import KeyboardCore
@testable import KeyboardStudio

private struct DeniedHID: SayoHIDTransport {
    func accessStatus() -> SayoKeyboardAccessStatus { .denied }
    func requestAccess() -> Bool { false }
    func findDevice() throws -> DeviceIdentity { throw SayoDeviceServiceError.keyboardAccessRequired }
    func transact(_ packet: SayoPacket, boundTo identity: DeviceIdentity) throws -> SayoPacket {
        throw SayoDeviceServiceError.keyboardAccessRequired
    }
}

struct DeviceRefreshTests {
    // Refresh must not leave pad A's secrets/settings available for pad B,
    // even when the new connection cannot be read.
    @Test @MainActor
    func failedRefreshDiscardsPriorDeviceSettingsAndSecretConsent() async {
        let model = AppModel(deviceService: SayoDeviceService(transport: DeniedHID()), startsAutomatically: false)
        model.passwordSlots = [.init(number: 0, name: "fixture-secret", rawName: [])]
        model.secretsAreLoaded = true
        model.includeSecretsInBackup = true
        model.editableDeviceName = "Previous pad"
        model.scriptImage = [1, 2, 0xFF, 0xFF]
        model.stringSlots = [.init(number: 0, mode: 0, values: [42])]
        await model.refreshDevice()
        #expect(model.deviceSnapshot == nil)
        #expect(model.passwordSlots.isEmpty)
        #expect(!model.secretsAreLoaded)
        #expect(!model.includeSecretsInBackup)
        #expect(model.editableDeviceName.isEmpty)
        #expect(model.scriptImage.isEmpty)
        #expect(model.stringSlots.isEmpty)
    }
}

final class SwappableHID: SayoHIDTransport {
    let supportsStrings: Bool

    /// The pad also has palettes, script names and a script image, as an O2L has.
    let isFullPad: Bool
    let palettes = OSAllocatedUnfairLock(initialState: [UInt8: [UInt8]]())
    let scriptNames = OSAllocatedUnfairLock(initialState: [UInt8: [UInt8]]())
    let scriptImage = OSAllocatedUnfairLock(initialState: [UInt8](arrayLiteral: 1, 2, 0xFF, 0xFF))

    init(supportsStrings: Bool = true, isFullPad: Bool = false) {
        self.supportsStrings = supportsStrings
        self.isFullPad = isFullPad
    }

    let nameBytes = OSAllocatedUnfairLock(initialState: [UInt8]())
    let lights = OSAllocatedUnfairLock(initialState: [UInt8: SayoLightingV2Configuration]())
    let serial = OSAllocatedUnfairLock<String?>(initialState: "A")

    let access = OSAllocatedUnfairLock<SayoKeyboardAccessStatus>(initialState: .granted)
    enum NameRead: Sendable { case success, disconnect, revokeAccess, reject }
    let nameRead = OSAllocatedUnfairLock<NameRead>(initialState: .success)

    func accessStatus() -> SayoKeyboardAccessStatus { access.withLock { $0 } }
    func requestAccess() -> Bool { false }
    func findDevice() throws -> DeviceIdentity {
        guard let serial = serial.withLock({ $0 }) else {
            throw SayoDeviceServiceError.transport("Disconnected")
        }
        return DeviceIdentity(product: "Pad", manufacturer: "Test", serialNumber: serial,
                              vendorID: 0x8089, productID: 0x000C, locationID: 1)
    }

    func transact(_ packet: SayoPacket, boundTo identity: DeviceIdentity) throws -> SayoPacket {
        switch packet.command {
        case 0:
            return SayoPacket(command: 0, payload: [0, 1, 0, 1, 0, 0, 0, 0, 22, 8, 0x10] + (supportsStrings ? [0x0C] : [])
                + (isFullPad ? [0x11, 0xF1, 0xF0] : []))
        case 0x0C:
            if packet.payload.first == 1 { return SayoPacket(command: 0, payload: packet.payload) }
            return SayoPacket(command: 0, payload: packet.payload + [0])
        case 0x11 where isFullPad:
            let number = packet.payload[1]
            if packet.payload.first == 1 { palettes.withLock { $0[number] = Array(packet.payload.dropFirst(2)) } }
            let palette = palettes.withLock { $0[number] } ?? [0] + Array(repeating: 40 * (number + 1), count: 57)
            return SayoPacket(command: 0, payload: [0, number] + palette)
        case 0xF1 where isFullPad:
            let number = packet.payload[1]
            if packet.payload.first == 1 { scriptNames.withLock { $0[number] = Array(packet.payload.dropFirst(2)) } }
            return SayoPacket(command: 0, payload: [0, number] + (scriptNames.withLock { $0[number] } ?? Array(repeating: 0, count: 32)))
        case 0xF0 where isFullPad:
            let address = Int(packet.payload[0]) << 8 | Int(packet.payload[1])
            let bytes = Array(packet.payload.dropFirst(2))
            return scriptImage.withLock { image in
                guard !bytes.isEmpty else {
                    return SayoPacket(command: 0, payload: Array(image.dropFirst(address).prefix(SayoPacket.maximumPayloadLength)))
                }
                image += [UInt8](repeating: 0, count: max(0, address + bytes.count - image.count))
                image.replaceSubrange(address ..< address + bytes.count, with: bytes)
                return SayoPacket(command: 0)
            }
        case 0x10:
            let number = packet.payload[1]
            if packet.payload.first == 1 {
                let light = SayoLightingV2Configuration(number: number, mode: packet.payload[2],
                                                       values: Array(packet.payload.dropFirst(3)))
                lights.withLock { $0[number] = light }
            }
            let light = lights.withLock { $0[number] }
            return SayoPacket(command: 0, payload: [0, number, light?.mode ?? 0] +
                (light?.values ?? Array(repeating: 0, count: 9)))
        case 4:
            return SayoPacket(command: 0)
        case 8 where packet.payload.first == 1:
            nameBytes.withLock { $0 = Array(packet.payload.dropFirst()) }
            return SayoPacket(command: 0)
        case 8 where packet.payload.first == 0:
            switch nameRead.withLock({ $0 }) {
            case .disconnect:
                serial.withLock { $0 = nil }
                throw SayoDeviceServiceError.transport("Disconnected during setup")
            case .revokeAccess:
                access.withLock { $0 = .denied }
                throw SayoDeviceServiceError.keyboardAccessRequired
            case .reject:
                return SayoPacket(command: 1, payload: [])
            case .success:
                return SayoPacket(command: 0, payload: [0] + nameBytes.withLock { $0 })
            }
        case 22 where packet.payload.first == 0:
            var header = [UInt8](repeating: 0, count: 16)
            header[1] = packet.payload[1]
            return SayoPacket(command: 0, payload: header + [0, 0, 4, 0, 0, 0, 0, 0])
        default:
            Issue.record("Unexpected transaction for \(identity.serialNumber)")
            throw SayoDeviceServiceError.transport("Only snapshot reads are supported")
        }
    }
}

extension DeviceRefreshTests {
    @Test @MainActor
    func incompleteBackupSkipsDestinationAndRequestsRefresh() async {
        let transport = SwappableHID()
        transport.nameRead.withLock { $0 = .reject }
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        model.exportBackup { _ in
            Issue.record("An invalid backup should not open the save panel")
            return url
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(model.configurationMessage.contains("Refresh"))
    }

    @Test @MainActor
    func startingBackupSurvivesSaveAndRefresh() async throws {
        let transport = SwappableHID()
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        var before = try exportedBackup(model)
        model.editableDeviceName = "New name"
        await model.saveDeviceName()
        try #require(model.configurationMessage.contains("Device name saved"))
        await model.refreshDevice()
        try #require(model.editableDeviceName == "New name")
        let original = try exportedBackup(model, starting: true)
        try original.validate(for: #require(model.deviceSnapshot))
        // The two exports can have different creation times.
        before.createdAt = original.createdAt
        #expect(original == before)
    }

    @Test @MainActor
    func tooLongDeviceNameIsRefusedAndKeptForEditing() async {
        let transport = SwappableHID()
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        model.editableDeviceName = "Desk pad"
        await model.saveDeviceName()
        let saved = transport.nameBytes.withLock { $0 }
        model.editableDeviceName = "Living room pad!"
        await model.saveDeviceName()
        #expect(model.configurationMessage.contains("not saved"))
        #expect(model.configurationMessage.contains("15"))
        #expect(model.editableDeviceName == "Living room pad!")
        #expect(transport.nameBytes.withLock { $0 } == saved)
        // The refusal must not block the next save.
        model.editableDeviceName = "Living room pad"
        await model.saveDeviceName()
        #expect(model.configurationMessage.contains("Device name saved"))
    }

    @Test @MainActor
    func shortenedTextIsReportedWhenSaved() async {
        let model = AppModel(deviceService: SayoDeviceService(transport: SwappableHID()), startsAutomatically: false)
        await model.refreshDevice()
        // 27 letters and a two-byte one: 29 bytes, and the last letter must not be split.
        model.setTextValue(String(repeating: "a", count: 27) + "é", for: 0)
        #expect(model.configurationMessage.contains("28"))
        // The text field repeats what it now shows.
        model.setTextValue(String(repeating: "a", count: 27), for: 0)
        await model.saveStrings()
        #expect(model.textValue(for: 0) == String(repeating: "a", count: 27))
        #expect(model.configurationMessage.contains("shortened"))
        model.setTextValue("Hello", for: 0)
        await model.saveStrings()
        #expect(model.configurationMessage == "Text slot 1 saved and verified.")
    }

    @Test @MainActor
    func startingBackupWaitsForFullReadPerKeyboard() async throws {
        // With no records after the name, a failed read can still look valid.
        let transport = SwappableHID(supportsStrings: false)
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        transport.serial.withLock { $0 = "B" }
        transport.nameRead.withLock { $0 = .reject }
        await model.refreshDevice()
        #expect(!model.hasStartingBackup)
        transport.nameRead.withLock { $0 = .success }
        transport.nameBytes.withLock { $0 = [66, 0, 0, 0] }
        await model.refreshDevice()
        let backup = try exportedBackup(model, starting: true)
        #expect(backup.serialNumber == "B")
        #expect(backup.deviceName == "B")
        try backup.validate(for: #require(model.deviceSnapshot))
    }

    @Test @MainActor
    func completeBackupPassesImportValidation() async throws {
        let model = AppModel(deviceService: SayoDeviceService(transport: SwappableHID()), startsAutomatically: false)
        await model.refreshDevice()
        let snapshot = try #require(model.deviceSnapshot)
        try exportedBackup(model).validate(for: snapshot)
    }

    @Test @MainActor
    func truncatedScriptNameSurvivesStartingAndEditedBackups() async throws {
        UserDefaults.standard.register(defaults: [StudioPreferences.statusLampEnabledKey: StudioPreferences.defaultStatusLampEnabled])
        let transport = SwappableHID(isFullPad: true)
        // Older versions cut script names halfway through a UTF-8 character.
        let stored = [UInt8](repeating: 0x61, count: 31) + [0xC3]
        transport.scriptNames.withLock { $0[1] = stored }
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        let snapshot = try #require(model.deviceSnapshot)
        try #require(model.hasStartingBackup)
        model.scriptSlots[0].name = "New name"
        for starting in [true, false] {
            let backup = try exportedBackup(model, starting: starting)
            try backup.validate(for: snapshot)
            #expect(backup.scriptNames[0].name == (starting ? "" : "New name"))
            #expect(backup.scriptNames[1].rawName == stored)
        }
    }

    @MainActor
    private func exportedBackup(_ model: AppModel, starting: Bool = false) throws -> SayoDeviceBackup {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        model.exportBackup(starting: starting) { _ in url }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SayoDeviceBackup.self, from: Data(contentsOf: url))
    }

    @Test(arguments: [true, false]) @MainActor
    func flashRestoresNormalLighting(afterFocus: Bool) async throws {
        let transport = SwappableHID()
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        let normal = model.lightingConfigurations
        try #require(normal.count >= 2)
        if afterFocus {
            await model.hyperdeck.onFocusChanged?(.init(total: 60, remaining: 0, isRunning: false, completedSessions: 1))
        } else {
            await model.hyperdeck.onRGB?(.purple)
        }
        #expect(transport.lights.withLock { $0[1]?.red } != 0)
        await model.hyperdeck.onRGB?(.green)
        #expect(transport.lights.withLock { $0[1]?.green } == HyperdeckRGBColor.green.green)
        try await Task.sleep(for: .seconds(1))
        for light in normal.prefix(2) {
            #expect(transport.lights.withLock { $0[light.number] } == light)
        }
    }

    // The pad stays powered when the app quits, so the next launch reads what is left on it.
    @Test @MainActor
    func quittingReturnsTheNormalLighting() async {
        let transport = SwappableHID()
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        let normal = model.lightingConfigurations
        await model.previewCodexDeckLight()
        #expect(transport.lights.withLock { $0[1]?.red } != 0)
        model.restoreLightingBeforeQuit()

        let relaunched = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await relaunched.refreshDevice()
        #expect(relaunched.lightingConfigurations == normal)
    }

    @Test(arguments: [true, false]) @MainActor
    func swapRequiresRefreshBeforeSaving(observeDisconnect: Bool) async throws {
        let transport = SwappableHID()
        let service = SayoDeviceService(transport: transport)
        let model = AppModel(deviceService: service, startsAutomatically: false)
        await model.refreshDevice()
        model.editableDeviceName = "Draft for A"
        await model.refreshDevicePresence()
        try #require(model.deviceSnapshot?.serialNumber == "A")
        #expect(model.editableDeviceName == "Draft for A")

        // Activation can miss the interval when the port was empty.
        transport.serial.withLock { $0 = nil }
        if observeDisconnect {
            await model.refreshDevicePresence()
            #expect(model.deviceSnapshot == nil)
        }
        transport.serial.withLock { $0 = "B" }
        await model.refreshDevicePresence()
        #expect(model.deviceSnapshot == nil)
        #expect(model.editableDeviceName == "Draft for A")
        await model.saveDeviceName()
        do {
            _ = try await service.readDeviceName()
            Issue.record("Reading without an explicit refresh should fail")
        } catch SayoDeviceServiceError.deviceSelectionRequired {}

        await model.refreshDevice()
        #expect(model.deviceSnapshot?.serialNumber == "B")
        #expect(model.editableDeviceName.isEmpty)
    }
}

extension DeviceRefreshTests {
    @Test(arguments: [SayoKeyboardAccessStatus.denied, .unknown]) @MainActor
    func losingAccessRequiresExplicitRefresh(status: SayoKeyboardAccessStatus) async throws {
        let transport = SwappableHID()
        let service = SayoDeviceService(transport: transport)
        let model = AppModel(deviceService: service, startsAutomatically: false)
        await model.refreshDevice()
        try #require(model.deviceSnapshot != nil)

        transport.access.withLock { $0 = status }
        await model.refreshDevicePresence()
        #expect(model.keyboardAccessStatus == status)
        #expect(!model.canUseDevice)
        #expect(model.keyboardConnectionLabel == "Keyboard access needed")
        #expect(model.deviceSnapshot == nil)
        #expect(!model.deviceMessage.contains("Connected"))
        transport.access.withLock { $0 = .granted }
        await model.refreshDevicePresence()
        #expect(model.deviceSnapshot == nil)
        #expect(!model.canUseDevice)
        #expect(model.keyboardConnectionLabel == "Keyboard not connected")
        do {
            _ = try await service.readDeviceName()
            Issue.record("Restoring permission must not restore selection")
        } catch SayoDeviceServiceError.deviceSelectionRequired {}
        await model.refreshDevice()
        #expect(model.deviceSnapshot?.serialNumber == "A")
    }

    @Test(arguments: [SwappableHID.NameRead.disconnect, .revokeAccess]) @MainActor
    fileprivate func losingDeviceDuringExtendedReadDoesNotPublishConnection(failure: SwappableHID.NameRead) async {
        let transport = SwappableHID()
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        transport.nameRead.withLock { $0 = failure }
        await model.refreshDevice()
        #expect(model.deviceSnapshot == nil)
        #expect(!model.deviceMessage.contains("Connected"))

        #expect(!model.canUseDevice)
        #expect(model.keyboardAccessStatus == (failure == .disconnect ? .granted : .denied))

        transport.nameRead.withLock { $0 = .success }
        transport.access.withLock { $0 = .granted }
        transport.serial.withLock { $0 = "B" }
        await model.refreshDevice()
        #expect(model.deviceSnapshot?.serialNumber == "B")
        #expect(model.deviceMessage.contains("Connected"))
        #expect(model.canUseDevice)
        #expect(model.keyboardConnectionLabel == "Keyboard connected")
    }

    @Test @MainActor
    func rejectedOptionalReadKeepsSelectedKeyboardUsable() async {
        let transport = SwappableHID()
        transport.nameRead.withLock { $0 = .reject }
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        #expect(model.deviceSnapshot?.serialNumber == "A")
        #expect(model.canUseDevice)
        #expect(model.configurationMessage.contains("extended feature failed"))
    }
}

extension DeviceRefreshTests {
    // Refresh empties the lists while the page is open. A row that still reads
    // its old index then ends the app.
    @Test(arguments: ["effects", "palettes"]) @MainActor
    func refreshWithLightingOpenKeepsTheAppRunning(rows: String) async throws {
        let model = AppModel(deviceService: SayoDeviceService(transport: SwappableHID()), startsAutomatically: false)
        await model.refreshDevice()
        if rows == "palettes" {
            model.lightingConfigurations = []
            model.colorTables = [SayoIndexedRecord(number: 0, mode: 0, values: Array(repeating: 9, count: 57))]
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LightingStudioView(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        await model.refreshDevice()
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.canUseDevice)
    }
}

@Test func backupReplacesPublicFilePrivately() throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: directory) }
    let url = directory.appendingPathComponent("backup.json")
    try Data().write(to: url)
    try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    let data = Data("{}".utf8)
    try writePrivateBackup(data, to: url)
    let attributes = try manager.attributesOfItem(atPath: url.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    #expect(try Data(contentsOf: url) == data)
}
