import Foundation
import os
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

private final class SwappableHID: SayoHIDTransport {
    let serial = OSAllocatedUnfairLock<String?>(initialState: "A")

    func accessStatus() -> SayoKeyboardAccessStatus { .granted }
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
            return SayoPacket(command: 0, payload: [0, 1, 0, 1, 0, 0, 0, 0, 22])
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
