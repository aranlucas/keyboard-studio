import Foundation

public enum SayoProtocolError: Error, LocalizedError, Equatable {
    case invalidPacket(String)
    case invalidBackup(String)
    case deviceRejected(command: UInt8, code: UInt8)
    case unsupportedConfiguration
    case tooLong(item: String, length: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case let .invalidPacket(reason):
            "Invalid SayoDevice packet: \(reason)"
        case let .invalidBackup(reason):
            "Invalid Keyboard Studio backup: \(reason)"
        case let .deviceRejected(command, code):
            "The keyboard rejected command \(command) with code \(code)."
        case .unsupportedConfiguration:
            "This firmware does not expose a supported button-mapping command."
        case let .tooLong(item, length, limit):
            "The \(item) needs \(length) characters and the keyboard holds \(limit). Accented letters and emoji can count as more than one."
        }
    }
}

public struct SayoPacket: Equatable, Sendable {
    public static let reportID: UInt8 = 0x02
    public static let reportLength = 64
    private static let payloadOffset = 3
    private static let trailerLength = 1
    static let maximumPayloadLength = reportLength - payloadOffset - trailerLength

    public var command: UInt8
    public var payload: [UInt8]

    var trailerIndex: Int { Self.payloadOffset + payload.count }

    public init(command: UInt8, payload: [UInt8] = []) {
        self.command = command
        self.payload = payload
    }

    public func encoded() throws -> [UInt8] {
        guard payload.count <= Self.maximumPayloadLength else {
            throw SayoProtocolError.invalidPacket("payload is longer than \(Self.maximumPayloadLength) bytes")
        }

        var bytes = [UInt8](repeating: 0, count: Self.reportLength)
        bytes[0] = Self.reportID
        bytes[1] = command
        bytes[2] = UInt8(payload.count)
        let payloadEnd = trailerIndex
        bytes.replaceSubrange(Self.payloadOffset ..< payloadEnd, with: payload)
        bytes[payloadEnd] = bytes.prefix(payloadEnd).reduce(0, &+)
        return bytes
    }

    public enum ChecksumValidation: Equatable, Sendable {
        case required
        case opaqueFirmwareResponseTrailer
    }

    public static func decode(
        _ bytes: [UInt8],
        checksumValidation: ChecksumValidation = .required
    ) throws -> SayoPacket {
        guard bytes.count >= payloadOffset + trailerLength else {
            throw SayoProtocolError.invalidPacket("report is shorter than four bytes")
        }
        guard bytes[0] == reportID else {
            throw SayoProtocolError.invalidPacket("unexpected report ID 0x\(String(bytes[0], radix: 16))")
        }

        let payloadLength = Int(bytes[2])
        let payloadEnd = payloadOffset + payloadLength
        guard payloadLength <= maximumPayloadLength, bytes.count >= payloadEnd + trailerLength else {
            throw SayoProtocolError.invalidPacket("declared payload length is out of bounds")
        }

        let expected = bytes.prefix(payloadEnd).reduce(0, &+)
        guard checksumValidation == .opaqueFirmwareResponseTrailer
            || bytes[payloadEnd] == expected
        else {
            throw SayoProtocolError.invalidPacket("checksum mismatch")
        }
        return SayoPacket(command: bytes[1], payload: Array(bytes[payloadOffset ..< payloadEnd]))
    }
}
