import Foundation

public struct SayoLightingV2Configuration: Codable, Equatable, Sendable {
    private static let headerLength = 3
    private static let minimumValueCount = 9
    static let maximumValueCount = SayoPacket.maximumPayloadLength - headerLength

    public var number: UInt8
    public var mode: UInt8
    public var values: [UInt8]

    var hasValidValueCount: Bool {
        (Self.minimumValueCount ... Self.maximumValueCount).contains(values.count)
    }

    public init(number: UInt8, mode: UInt8, values: [UInt8]) {
        self.number = number
        self.mode = mode
        self.values = values
    }

    func writePacket() -> SayoPacket {
        SayoPacket(command: 0x10, payload: [1, number, mode] + values)
    }

    static func decode(_ response: SayoPacket) throws -> Self {
        guard response.payload.count >= headerLength else {
            throw SayoProtocolError.invalidPacket("Lighting v2 response is shorter than three bytes")
        }
        return Self(
            number: response.payload[1],
            mode: response.payload[2],
            values: Array(response.payload.dropFirst(headerLength))
        )
    }

    public func settingStaticColor(red: UInt8, green: UInt8, blue: UInt8) throws -> Self {
        guard values.count >= 9 else {
            throw SayoProtocolError.invalidPacket("Lighting v2 record has fewer than nine value bytes")
        }
        var updatedValues = values
        updatedValues.replaceSubrange(0 ..< 9, with: [0, 0, 0, red, green, blue, 0, 0, 0])
        return Self(number: number, mode: 0, values: updatedValues)
    }

    public var effect: SayoLightingEffect? {
        get { SayoLightingEffect(rawValue: mode) }
        set { if let newValue { mode = newValue.rawValue } }
    }

    public var colorSource: UInt8 {
        get { values.indices.contains(0) ? values[0] : 0 }
        set { if values.indices.contains(0) { values[0] = newValue } }
    }

    public var speed: UInt8 {
        get { values.indices.contains(1) ? values[1] : 0 }
        set { if values.indices.contains(1) { values[1] = newValue } }
    }

    public var event: UInt8 {
        get { values.indices.contains(2) ? values[2] : 0 }
        set { if values.indices.contains(2) { values[2] = newValue } }
    }

    public var red: UInt8 {
        get { values.indices.contains(3) ? values[3] : 0 }
        set { if values.indices.contains(3) { values[3] = newValue } }
    }

    public var green: UInt8 {
        get { values.indices.contains(4) ? values[4] : 0 }
        set { if values.indices.contains(4) { values[4] = newValue } }
    }

    public var blue: UInt8 {
        get { values.indices.contains(5) ? values[5] : 0 }
        set { if values.indices.contains(5) { values[5] = newValue } }
    }

    public var onTime: UInt8 {
        get { values.indices.contains(6) ? values[6] : 0 }
        set { if values.indices.contains(6) { values[6] = newValue } }
    }

    public var offTime: UInt8 {
        get { values.indices.contains(7) ? values[7] : 0 }
        set { if values.indices.contains(7) { values[7] = newValue } }
    }

    public var colorTable: UInt8 {
        get { values.indices.contains(8) ? values[8] : 0 }
        set { if values.indices.contains(8) { values[8] = newValue } }
    }
}

public struct SayoIndexedRecord: Equatable, Codable, Sendable, Identifiable {
    private static let headerLength = 3
    private static let maximumValueCount = SayoPacket.maximumPayloadLength - headerLength

    public var id: Int { number }
    public var number: Int
    public var mode: UInt8
    public var values: [UInt8]

    var hasValidValueCount: Bool { values.count <= Self.maximumValueCount }

    public init(number: Int, mode: UInt8, values: [UInt8]) {
        self.number = number
        self.mode = mode
        self.values = values
    }

    public static let maximumTextBytes = 28

    /// Firmware text records store UTF-8 bytes in pairs; bytes after the first
    /// 56 belong to the firmware and must survive text edits.
    public var textValue: String {
        get {
            var bytes: [UInt8] = []
            var index = 0
            while index + 1 < min(56, values.count) {
                if values[index] == 0, values[index + 1] != 0 {
                    bytes.append(values[index + 1])
                } else if values[index] != 0 || values[index + 1] != 0 {
                    bytes.append(values[index])
                    bytes.append(values[index + 1])
                } else { break }
                index += 2
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        set {
            var bytes: [UInt8] = []
            // Leave out whole characters, never half of one.
            for character in newValue {
                guard bytes.count + character.utf8.count <= Self.maximumTextBytes else { break }
                bytes += character.utf8
            }
            let encoded = bytes.flatMap { [UInt8(0), $0] }
            let tail = Array(values.dropFirst(56))
            values = encoded + [UInt8](repeating: 0, count: 56 - encoded.count) + tail
        }
    }

    public static func decode(response: SayoPacket, requestCommand: UInt8) throws -> Self {
        guard response.command == 0 else {
            throw SayoProtocolError.deviceRejected(command: requestCommand, code: response.command)
        }
        guard response.payload.count >= headerLength else {
            throw SayoProtocolError.invalidPacket("indexed record response is shorter than three bytes")
        }
        return Self(
            number: Int(response.payload[1]),
            mode: response.payload[2],
            values: Array(response.payload.dropFirst(headerLength))
        )
    }

    public func writePacket(command: UInt8) throws -> SayoPacket {
        guard let encodedNumber = UInt8(exactly: number) else {
            throw SayoProtocolError.invalidPacket("indexed record number is outside the UInt8 range")
        }
        try validateValueCount()
        return SayoPacket(command: command, payload: [1, encodedNumber, mode] + values)
    }

    func validateValueCount() throws {
        guard hasValidValueCount else {
            throw SayoProtocolError.invalidPacket("indexed record has more than \(Self.maximumValueCount) value bytes")
        }
    }
}

public struct SayoNamedSlot: Equatable, Codable, Sendable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public var name: String
    public var rawName: [UInt8]

    public init(number: Int, name: String, rawName: [UInt8]) {
        self.number = number
        self.name = name
        self.rawName = rawName
    }

    /// An untouched name goes back as it was read. Its bytes may not be valid
    /// text, and the readable form of such a name is longer and different.
    var scriptNameBytes: [UInt8] {
        let stored = rawName.prefix { $0 != 0 }
        guard String(decoding: stored, as: UTF8.self).utf8.elementsEqual(name.utf8) else { return Array(name.utf8) }
        return Array(stored.prefix(SayoSlotFormat.script.maximumNameBytes))
    }
}

public struct SayoDeviceIdentityConfiguration: Equatable, Codable, Sendable {
    public var vendorID: UInt16
    public var productID: UInt16

    public init(vendorID: UInt16, productID: UInt16) {
        self.vendorID = vendorID
        self.productID = productID
    }
}

// Observed O2L V2 banks: discovery must not probe unsupported indices.
public enum SayoO2LRecordBounds {
    public static let lighting = 2
    public static let colorTables = 6
    public static let scriptNames = 2
    public static let strings = 16
}

enum SayoSlotFormat {
    case script, password

    var maximumNameBytes: Int { self == .script ? 32 : 57 }
    var maximumRawNameBytes: Int { self == .script ? 32 : 58 }

    func encode(_ name: String) -> [UInt8] {
        encode(Array(name.utf8))
    }

    func encode(_ name: [UInt8]) -> [UInt8] {
        let bytes = Array(name.prefix(maximumNameBytes))
        switch self {
        case .script: return bytes + [UInt8](repeating: 0, count: maximumNameBytes - bytes.count)
        case .password: return bytes + [0]
        }
    }

    func decodedName(_ name: String) -> String {
        String(decoding: encode(name).prefix { $0 != 0 }, as: UTF8.self)
    }
}
