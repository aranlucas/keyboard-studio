import Foundation
import KeyboardCore
import Testing

private func thrownSayoError(_ operation: () throws -> Any) -> SayoProtocolError? {
    do {
        _ = try operation()
        return nil
    } catch {
        return error as? SayoProtocolError
    }
}

private func serviceThrowsDeviceSelectionRequired(_ operation: () async throws -> Any) async -> Bool {
    do {
        _ = try await operation()
        return false
    } catch {
        guard let error = error as? SayoDeviceServiceError else { return false }
        if case .deviceSelectionRequired = error { return true }
        return false
    }
}

struct SayoPacketTests {
    @Test
    func encodeDecodeRoundTripUsesAdditiveChecksum() throws {
        let packet = SayoPacket(command: 0x04, payload: [0x72, 0x96])

        let encoded = try packet.encoded()

        #expect(encoded.count == 64)
        #expect(Array(encoded.prefix(6)) == [0x02, 0x04, 0x02, 0x72, 0x96, 0x10])
        let decoded = try SayoPacket.decode(encoded)
        #expect(decoded == packet)
    }

    @Test
    func fullReportUsesItsLastByteForTheChecksum() throws {
        let packet = SayoPacket(command: 0x04, payload: [UInt8](repeating: 1, count: 60))

        let encoded = try packet.encoded()

        #expect(encoded.count == 64)
        #expect(Array(encoded.prefix(3)) == [0x02, 0x04, 60])
        #expect(encoded.last == 0x7E)
        #expect(try SayoPacket.decode(encoded) == packet)
    }

    @Test
    func decodeRejectsInvalidChecksumAndPayloadBounds() throws {
        var corrupt = try SayoPacket(command: 0, payload: [1, 2, 3]).encoded()
        corrupt[6] ^= 0xFF

        #expect(thrownSayoError { try SayoPacket.decode(corrupt) } == .invalidPacket("checksum mismatch"))

        let truncated = [SayoPacket.reportID, 0, 3, 1]
        #expect(
            thrownSayoError { try SayoPacket.decode(truncated) }
                == .invalidPacket("declared payload length is out of bounds")
        )

        let oversized = [SayoPacket.reportID, 0, 61] + [UInt8](repeating: 0, count: 61)
        #expect(
            thrownSayoError { try SayoPacket.decode(oversized) }
                == .invalidPacket("declared payload length is out of bounds")
        )

        #expect(
            thrownSayoError {
                try SayoPacket(command: 0, payload: [UInt8](repeating: 0, count: 61)).encoded()
            } == .invalidPacket("payload is longer than 60 bytes")
        )
    }

    @Test
    func buttonWriteRejectsNumbersOutsideTheWireRange() {
        let layer = SayoKeyLayer(id: 0, keyCodes: [0x04, 0, 0])
        let negative = SayoButtonConfiguration(
            number: -1,
            header: [UInt8](repeating: 0, count: 16),
            layers: [layer],
            usesModernKeyMap: true
        )
        let oversized = SayoButtonConfiguration(
            number: 256,
            header: [UInt8](repeating: 0, count: 16),
            layers: [layer],
            usesModernKeyMap: true
        )

        #expect(
            thrownSayoError { try negative.writePacket() }
                == .invalidPacket("button number is outside the UInt8 range")
        )
        #expect(
            thrownSayoError { try oversized.writePacket() }
                == .invalidPacket("button number is outside the UInt8 range")
        )
    }

    @Test
    func indexedRecordWriteRejectsValuesOutsideTheWireRange() {
        let oversized = SayoIndexedRecord(number: 0, mode: 0, values: [UInt8](repeating: 0, count: 58))

        #expect(
            thrownSayoError { try oversized.writePacket(command: 0x0C) }
                == .invalidPacket("indexed record has more than 57 value bytes")
        )
    }
}

struct SayoBackupValidationTests {
    private let buttons = [
        SayoButtonConfiguration(
            number: 0,
            header: [UInt8](repeating: 0, count: 16),
            layers: [SayoKeyLayer(id: 0, keyCodes: [0x04, 0, 0])],
            usesModernKeyMap: true
        ),
        SayoButtonConfiguration(
            number: 1,
            header: [UInt8](repeating: 0, count: 16),
            layers: [SayoKeyLayer(id: 0, keyCodes: [0x05, 0, 0])],
            usesModernKeyMap: true
        ),
    ]

    private var snapshot: SayoDeviceSnapshot {
        SayoDeviceSnapshot(
            product: "SayoDevice O2L V2",
            manufacturer: "SayoDevice",
            serialNumber: "test-device",
            vendorID: SayoDeviceService.vendorID,
            productID: SayoDeviceService.productID,
            locationID: 0,
            firmwareVersion: 1,
            modelCode: 2,
            supportedCommands: [],
            buttons: buttons
        )
    }

    private var backup: SayoDeviceBackup {
        SayoDeviceBackup(
            product: "SayoDevice O2L V2",
            serialNumber: "test-device",
            modelCode: 2,
            firmwareVersion: 1,
            buttons: buttons,
            lighting: [],
            colorTables: [],
            scriptNames: [],
            scriptImage: [],
            deviceName: "",
            strings: []
        )
    }

    @Test
    func matchingBackupPassesIdentityAndCapabilityValidation() throws {
        try backup.validate(for: snapshot)
    }

    @Test
    func scriptBackupChecksBothStoredBytesAndEditedNames() throws {
        var device = snapshot
        device.supportedCommands = [0xF1]
        var candidate = backup
        let stored = [UInt8](repeating: 0x61, count: 31) + [0xC3]
        candidate.scriptNames = [
            SayoNamedSlot(number: 0, name: String(decoding: stored, as: UTF8.self), rawName: stored),
            SayoNamedSlot(number: 1, name: "", rawName: []),
        ]
        try candidate.validate(for: device)

        candidate.scriptNames[0].name = String(repeating: "b", count: 33)
        #expect(throws: SayoProtocolError.self) { try candidate.validate(for: device) }
        candidate.scriptNames[0].name = "Short"
        candidate.scriptNames[0].rawName.append(0)
        #expect(throws: SayoProtocolError.self) { try candidate.validate(for: device) }
    }

    @Test
    func backupRejectsDataForUnsupportedCommands() {
        var invalid = backup
        invalid.scriptImage = [0x11, 0x04, 0xFF]

        #expect(
            thrownSayoError { try invalid.validate(for: snapshot) }
                == .invalidBackup("backup contains script bytecode unsupported by this keyboard")
        )
    }

    @Test
    func backupRejectsDifferentPhysicalDevice() {
        var invalid = backup
        invalid.serialNumber = "another-device"

        #expect(
            thrownSayoError { try invalid.validate(for: snapshot) }
                == .invalidBackup("backup serial number does not match the connected keyboard")
        )
    }

    @Test
    func backupRejectsDifferentFirmware() {
        var invalid = backup
        invalid.firmwareVersion = 2

        #expect(
            thrownSayoError { try invalid.validate(for: snapshot) }
                == .invalidBackup("backup firmware does not match the connected keyboard")
        )
    }
}

struct SayoDeviceSelectionTests {
    @Test
    func destructiveWritesRequireAnExplicitSnapshotSelection() async {
        let service = SayoDeviceService()

        #expect(
            await serviceThrowsDeviceSelectionRequired { try await service.saveToFlash() }
        )
    }
}

struct HyperdeckGestureRecognizerTests {
    private let timing = HyperdeckGestureTiming(
        chordWindow: 0.25,
        sequenceWindow: 0.5,
        holdThreshold: 0.75,
        bothHoldThreshold: 1.5
    )

    private func event(
        _ key: HyperdeckKey,
        _ phase: HyperdeckKeyPhase,
        at timestamp: TimeInterval
    ) -> HyperdeckPhysicalEvent {
        HyperdeckPhysicalEvent(key: key, phase: phase, timestamp: timestamp)
    }

    @Test
    func singleHoldFlushesOnlyAtItsDeadline() {
        var recognizer = HyperdeckGestureRecognizer(timing: timing)

        #expect(recognizer.handle(event(.left, .down, at: 0)).isEmpty)
        #expect(abs((recognizer.nextDeadline ?? -1) - timing.holdThreshold) < 0.000_001)
        #expect(recognizer.flush(at: timing.holdThreshold - 0.001).isEmpty)
        #expect(recognizer.flush(at: timing.holdThreshold) == [.leftHold])
        #expect(recognizer.nextDeadline == nil)
        #expect(recognizer.handle(event(.left, .up, at: 1)).isEmpty)
    }

    @Test
    func deferredTapFlushesAtInclusiveSequenceBoundary() {
        var recognizer = HyperdeckGestureRecognizer(timing: timing)

        #expect(recognizer.handle(event(.left, .down, at: 2)).isEmpty)
        #expect(recognizer.handle(event(.left, .up, at: 2.1)).isEmpty)
        #expect(abs((recognizer.nextDeadline ?? -1) - 2.6) < 0.000_001)
        #expect(recognizer.flush(at: 2.599).isEmpty)
        #expect(recognizer.flush(at: 2.6) == [.leftTap])
        #expect(recognizer.nextDeadline == nil)
    }

    @Test
    func bothHoldFlushesAtItsDeadlineWithoutDuplicateOnRelease() {
        var recognizer = HyperdeckGestureRecognizer(timing: timing)

        #expect(recognizer.handle(event(.left, .down, at: 4)).isEmpty)
        #expect(recognizer.handle(event(.right, .down, at: 4.25)).isEmpty)
        #expect(abs((recognizer.nextDeadline ?? -1) - 5.5) < 0.000_001)
        #expect(recognizer.flush(at: 5.499).isEmpty)
        #expect(recognizer.flush(at: 5.5) == [.bothHold])
        #expect(recognizer.nextDeadline == nil)
        #expect(recognizer.handle(event(.left, .up, at: 5.6)).isEmpty)
        #expect(recognizer.handle(event(.right, .up, at: 5.7)).isEmpty)
    }

    @Test
    func chordWindowIsInclusiveAndOutsideEventsBecomeAnOrderedSequence() {
        var boundary = HyperdeckGestureRecognizer(timing: timing)
        #expect(boundary.handle(event(.left, .down, at: 0)).isEmpty)
        #expect(boundary.handle(event(.right, .down, at: timing.chordWindow)).isEmpty)
        #expect(boundary.handle(event(.left, .up, at: 0.35)).isEmpty)
        #expect(boundary.handle(event(.right, .up, at: 0.4)) == [.bothTap])

        var outside = HyperdeckGestureRecognizer(timing: timing)
        #expect(outside.handle(event(.left, .down, at: 1)).isEmpty)
        #expect(outside.handle(event(.right, .down, at: 1.251)).isEmpty)
        #expect(outside.handle(event(.left, .up, at: 1.35)).isEmpty)
        #expect(outside.handle(event(.right, .up, at: 1.4)) == [.leftThenRight])
    }

    // The second press is too slow to join the first tap, so both must count.
    @Test(arguments: [HyperdeckKey.left, .right])
    func slowSecondTapKeepsTheFirst(second: HyperdeckKey) {
        var recognizer = HyperdeckGestureRecognizer(timing: timing)
        var gestures = recognizer.handle(event(.left, .down, at: 0))
        gestures += recognizer.handle(event(.left, .up, at: 0.1))
        gestures += recognizer.handle(event(second, .down, at: 0.4))
        gestures += recognizer.handle(event(second, .up, at: 0.7))
        gestures += recognizer.flush(at: 1.2)
        #expect(gestures == [.leftTap, second == .left ? .leftTap : .rightTap])
    }

    @Test
    func tapBeforeAHoldOrChordComesFirst() {
        // The hold is due before the sequence window ends.
        var hold = HyperdeckGestureRecognizer(timing: .init(chordWindow: 0.05, sequenceWindow: 0.8, holdThreshold: 0.3))
        _ = hold.handle(event(.left, .down, at: 0))
        _ = hold.handle(event(.left, .up, at: 0.1))
        #expect(hold.handle(event(.right, .down, at: 0.2)).isEmpty)
        #expect(hold.flush(at: 0.5) == [.leftTap, .rightHold])
        #expect(hold.handle(event(.right, .up, at: 1)).isEmpty)
        #expect(hold.nextDeadline == nil)

        var chord = HyperdeckGestureRecognizer(timing: timing)
        var gestures = chord.handle(event(.left, .down, at: 0))
        gestures += chord.handle(event(.left, .up, at: 0.1))
        gestures += chord.handle(event(.left, .down, at: 0.3))
        gestures += chord.handle(event(.right, .down, at: 0.35))
        gestures += chord.handle(event(.left, .up, at: 0.4))
        gestures += chord.handle(event(.right, .up, at: 0.45))
        #expect(gestures == [.leftTap, .bothTap])
    }
}

struct SayoTextRecordTests {
    // Firmware records terminate at a zero pair and accept both raw and padded bytes.
    @Test func decodesMixedPairsAndStopsAtTerminator() {
        let record = SayoIndexedRecord(number: 0, mode: 0, values: [0, 65, 66, 67, 0, 0, 0, 68])
        #expect(record.textValue == "ABC")
    }

    @Test func editsBoundTextAndPreserveOpaqueSuffix() {
        var record = SayoIndexedRecord(number: 3, mode: 7, values: [UInt8](repeating: 0, count: 56) + [0xA5])
        record.textValue = String(repeating: "A", count: 29)
        #expect(record.values == Array(repeating: [UInt8(0), 65], count: 28).flatMap { $0 } + [0xA5])
        #expect(record.textValue == String(repeating: "A", count: 28))
        record.textValue = "B"
        #expect(Array(record.values.prefix(4)) == [0, 66, 0, 0])
        #expect(record.values.last == 0xA5)
        #expect(record.number == 3 && record.mode == 7)
    }
}

struct ReliabilityGestureTests {
    @Test
    func releasingOneChordKeyPreventsBothHold() {
        var recognizer = HyperdeckGestureRecognizer()
        #expect(recognizer.handle(.init(key: .left, phase: .down, timestamp: 0)).isEmpty)
        #expect(recognizer.handle(.init(key: .right, phase: .down, timestamp: 0.04)).isEmpty)
        #expect(recognizer.handle(.init(key: .left, phase: .up, timestamp: 0.1)).isEmpty)
        #expect(recognizer.nextDeadline == nil)
        #expect(recognizer.flush(at: 2).isEmpty)
        #expect(recognizer.handle(.init(key: .right, phase: .up, timestamp: 2.1)) == [.bothTap])
    }
}
