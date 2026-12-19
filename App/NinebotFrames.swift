import Foundation

/// Frame helpers lifted out of `VehicleBleClient` so they can be unit-tested
/// without CoreBluetooth. Byte-for-byte identical to the Android statics.
public enum NinebotFrames {
    public static let boardDIS: UInt8 = 0x01
    public static let boardTFT: UInt8 = 0x23
    public static let protocol2BTID: UInt8 = 0x3E

    public static let cmdIAPBegin: UInt8 = 7
    public static let cmdIAPWrite: UInt8 = 8
    public static let cmdIAPCRC: UInt8 = 9
    public static let cmdIAPReset: UInt8 = 10
    public static let cmdWriteNR: UInt8 = 3

    public static let disIAPLength = 128
    public static let tftIAPLength = 128

    public static let disHandleRGB1Index: UInt8 = 142
    public static let disHandleRGB2Index: UInt8 = 157

    public static let disBeginTimeout: TimeInterval = 3
    public static let disWriteTimeout: TimeInterval = 5
    public static let disCRCTimeout: TimeInterval = 5
    public static let tftBeginTimeout: TimeInterval = 5
    public static let tftWriteTimeout: TimeInterval = 5
    public static let tftCRCTimeout: TimeInterval = 5
    public static let iapGattCallbackWait: TimeInterval = 0.25
    public static let iapResetSettle: TimeInterval = 1.5
    public static let handleRGBWriteInterval: TimeInterval = 0.120
    public static let tftSmallPacketInterval: TimeInterval = 0.010

    /// `buildBoardPlainFrame`: 5A A5 len 3E board command index data.
    public static func boardPlainFrame(
        board: UInt8,
        command: UInt8,
        index: UInt8,
        data: [UInt8]
    ) -> [UInt8] {
        precondition(data.count <= 255, "IAP single packet exceeds 255 bytes")
        var frame: [UInt8] = [0x5A, 0xA5, UInt8(data.count), protocol2BTID, board, command, index]
        frame.append(contentsOf: data)
        return frame
    }

    public static func isIAPAckCommand(_ command: UInt8) -> Bool {
        command >= cmdIAPBegin && command <= 11
    }

    public static func isMatchingIAPAck(_ frame: [UInt8], minimumAckIndex: Int) -> Bool {
        guard frame.count >= 7 else { return false }
        // Java: a non-zero status is always accepted; only status == 0 carries
        // a meaningful 32-bit index that must have advanced.
        if minimumAckIndex < 0 || frame[6] != 0 { return true }
        guard frame.count >= 11 else { return true }
        return readIntLE(frame, 7) >= minimumAckIndex
    }

    public static func iapPayload(_ response: [UInt8]) -> [UInt8] {
        response.count <= 7 ? [] : Array(response[7...])
    }

    /// `calculateIapCrc`: one's complement of the byte sum.
    public static func iapCRC(_ data: [UInt8]) -> Int {
        var sum = 0
        for value in data { sum = (sum + Int(value)) & 0xFFFF_FFFF }
        return ~sum
    }

    public static func crcBytes(_ value: Int) -> [UInt8] {
        let word = UInt32(truncatingIfNeeded: value)
        return [
            UInt8(word & 0xFF),
            UInt8((word >> 8) & 0xFF),
            UInt8((word >> 16) & 0xFF),
            UInt8((word >> 24) & 0xFF)
        ]
    }

    public static func intLE(_ value: Int) -> [UInt8] {
        crcBytes(value)
    }

    public static func readUnsignedShortLE(_ data: [UInt8], _ offset: Int) -> Int {
        guard offset + 1 < data.count else { return 0 }
        return Int(data[offset]) | (Int(data[offset + 1]) << 8)
    }

    public static func readIntLE(_ data: [UInt8], _ offset: Int) -> Int {
        guard offset + 3 < data.count else { return 0 }
        let value = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        return Int(Int32(bitPattern: value))
    }

    public static func hex(_ value: String) -> [UInt8] {
        var out = [UInt8]()
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            out.append(UInt8(value[index..<next], radix: 16) ?? 0)
            index = next
        }
        return out
    }

    public static let bleSafeWriteLimit = 20

    /// Splits an encrypted wire frame into BLE ATT write chunks capped at 20 bytes
    /// so peripherals with a 20-byte UART buffer never receive oversized writes
    /// after an async MTU bump.
    public static func bleWriteChunks(_ wire: [UInt8], maximumLength: Int) -> [[UInt8]] {
        guard !wire.isEmpty else { return [] }
        let limit = max(1, min(maximumLength, bleSafeWriteLimit))
        var chunks: [[UInt8]] = []
        var offset = 0
        while offset < wire.count {
            let end = min(offset + limit, wire.count)
            chunks.append(Array(wire[offset..<end]))
            offset = end
        }
        return chunks
    }

    /// Attempt plan for 0x5D authentication: `(useWithResponse, timeout)`.
    public static func authAttempts(defaultWithoutResponse: Bool, supportsWithResponse: Bool) -> [(useWithResponse: Bool, timeout: TimeInterval)] {
        if !defaultWithoutResponse {
            return [(true, 3), (true, 3)]
        }
        var plan: [(Bool, TimeInterval)] = [(false, 3), (false, 3)]
        if supportsWithResponse {
            plan.append((true, 3))
        }
        return plan
    }
}

/// `VehicleBleClient.handleNotification`'s frame reassembler.
public struct NinebotFrameBuffer {
    private var buffer = [UInt8]()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    /// Appends a notification chunk and returns every complete wire frame.
    ///
    /// Java `handleNotification` appends to a `ByteArrayOutputStream`, scans for
    /// `5A A5`, drops non-matching leading bytes one at a time, and keeps the
    /// unconsumed tail for the next notification. Identical here, including the
    /// `payloadLength + 13` wire length.
    public mutating func append(_ chunk: [UInt8]) -> [[UInt8]] {
        buffer.append(contentsOf: chunk)
        var frames: [[UInt8]] = []
        var offset = 0
        while buffer.count - offset >= 3 {
            guard buffer[offset] == 0x5A, buffer[offset + 1] == 0xA5 else {
                offset += 1
                continue
            }
            let payloadLength = Int(buffer[offset + 2])
            let wireLength = payloadLength + 13
            if buffer.count - offset < wireLength { break }
            frames.append(Array(buffer[offset..<(offset + wireLength)]))
            offset += wireLength
        }
        if offset > 0 { buffer.removeFirst(offset) }
        return frames
    }

    /// Bytes currently held back waiting for the rest of a frame.
    public var pendingByteCount: Int { buffer.count }
}

enum HotspotField: UInt8 {
    case name = 0xe3, password = 0xeb, address = 0xef

    var label: String {
        switch self {
        case .name: return "热点名称"
        case .password: return "热点密码"
        case .address: return "仪表地址"
        }
    }

    var size: Int {
        switch self {
        case .name: return 16
        case .password: return 8
        case .address: return 4
        }
    }

    var request: [UInt8] {
        NinebotFrames.boardPlainFrame(board: NinebotFrames.boardTFT, command: 1,
                                      index: rawValue, data: [UInt8(size)])
    }

    func accepts(_ frame: [UInt8]) -> Bool {
        frame.count >= 7 && frame[3] == NinebotFrames.boardTFT &&
        frame[4] == NinebotFrames.protocol2BTID && frame[5] == 4 && frame[6] == rawValue
    }

    // Only a missing reply is retryable. Transport and authentication errors propagate.
    struct ReplyTimeout: LocalizedError {
        let field: HotspotField
        var errorDescription: String? { "读取\(field.label)超时" }
    }

    func read(log: (String) -> Void, attempt: () throws -> [UInt8]) throws -> [UInt8] {
        do {
            return try attempt()
        } catch is ReplyTimeout {
            log("读取\(label)超时，正在重试一次")
            return try attempt()
        }
    }
}
