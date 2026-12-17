import Foundation

/// 1:1 port of `com.reawork.tftpatcher.NinebotEncryption2`.
///
/// The Android class exposes `establish` / `establishPairing` / `encryptInitial`
/// / `decryptInitial` / `encryptFrame` / `decryptFrame`; the Swift version keeps
/// those names and the same byte layout (header + CTR body + 4-byte MAC +
/// big-endian counter), so frames from either implementation are interchangeable.
public final class NinebotEncryption2 {
    public enum Failure: Error, Equatable {
        case invalidFrame
        case initialFrameTooShort
        case frameTooShort
        case counterOutOfRange
        case sessionNotEstablished
        case invalidKeyLength
    }

    public struct DecryptedFrame {
        public let counter: Int
        public let valid: Bool
        public let plain: [UInt8]
    }

    private static let apkConstant: [UInt8] = [
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D
    ]

    private let first16: [UInt8]
    private let fallbackPassword: [UInt8]
    private let initialMask: [UInt8]

    private var sessionKey: [UInt8]?
    private var authParameter: [UInt8]?

    public init(bluetoothName: String?) throws {
        let ascii = NinebotEncryption2.ascii(bluetoothName ?? "")
        var first = [UInt8](repeating: 0, count: 16)
        for index in 0..<min(16, ascii.count) { first[index] = ascii[index] }
        first16 = first
        fallbackPassword = ascii.count > 16 ? Array(ascii[(ascii.count - 16)...]) : first
        do {
            let key = try NinebotEncryption2.keyFromDigest(
                SHA1.hash(first + NinebotEncryption2.apkConstant)
            )
            initialMask = AES128.encryptBlock(key: key, block: NinebotEncryption2.apkConstant)
        } catch {
            throw Failure.invalidKeyLength
        }
    }

    // MARK: - Session

    public func establish(password16: [UInt8], auth16: [UInt8]) throws {
        guard password16.count == 16, auth16.count == 16 else {
            throw Failure.invalidKeyLength
        }
        sessionKey = NinebotEncryption2.keyFromDigest(SHA1.hash(password16 + auth16))
        authParameter = auth16
    }

    public func establishPairing(auth16: [UInt8]) throws {
        try establish(password16: fallbackPassword, auth16: auth16)
    }

    // MARK: - Pre-communication (initial mask)

    public func encryptInitial(_ plainFrame: [UInt8]) throws -> [UInt8] {
        try NinebotEncryption2.requireFrame(plainFrame)
        var encryptedBody = [UInt8](repeating: 0, count: plainFrame.count - 3)
        var sum = 0
        for index in 3..<plainFrame.count {
            let value = plainFrame[index]
            encryptedBody[index - 3] = value ^ initialMask[(index - 3) & 15]
            sum = (sum + Int(value)) & 0xFFFF
        }
        let complemented = (~sum) & 0xFFFF
        var out = Array(plainFrame[0..<3])
        out.append(contentsOf: encryptedBody)
        out.append(contentsOf: [
            0, 0,
            UInt8(complemented & 0xFF),
            UInt8((complemented >> 8) & 0xFF),
            0, 0
        ])
        return out
    }

    public func decryptInitial(_ encryptedFrame: [UInt8]) throws -> [UInt8] {
        guard encryptedFrame.count >= 9 else { throw Failure.initialFrameTooShort }
        var plain = Array(encryptedFrame[0..<(encryptedFrame.count - 6)])
        for index in 3..<plain.count {
            plain[index] ^= initialMask[(index - 3) & 15]
        }
        return plain
    }

    // MARK: - Session frames

    public func encryptFrame(counter: Int, plainFrame: [UInt8]) throws -> [UInt8] {
        try requireSession()
        try NinebotEncryption2.requireFrame(plainFrame)
        guard counter >= 1, counter <= 0xFFFF else { throw Failure.counterOutOfRange }

        let encryptedBody = try counterXor(counter: counter, body: Array(plainFrame[3...]))
        let mac = try mac(counter: counter, plainFrame: plainFrame)
        var out = Array(plainFrame[0..<3])
        out.append(contentsOf: encryptedBody)
        out.append(contentsOf: mac)
        out.append(UInt8((counter >> 8) & 0xFF))
        out.append(UInt8(counter & 0xFF))
        return out
    }

    public func decryptFrame(_ encryptedFrame: [UInt8]) throws -> DecryptedFrame {
        try requireSession()
        guard encryptedFrame.count >= 9 else { throw Failure.frameTooShort }

        let counter = (Int(encryptedFrame[encryptedFrame.count - 2]) << 8)
            | Int(encryptedFrame[encryptedFrame.count - 1])
        let body = try counterXor(
            counter: counter,
            body: Array(encryptedFrame[3..<(encryptedFrame.count - 6)])
        )
        var plain = Array(encryptedFrame[0..<3])
        plain.append(contentsOf: body)

        let expected = try mac(counter: counter, plainFrame: plain)
        let actual = Array(encryptedFrame[(encryptedFrame.count - 6)..<(encryptedFrame.count - 2)])
        var valid = true
        for index in 0..<4 where expected[index] != actual[index] { valid = false }
        return DecryptedFrame(counter: counter, valid: valid, plain: plain)
    }

    // MARK: - Constructions

    private func counterXor(counter: Int, body: [UInt8]) throws -> [UInt8] {
        let nonce = self.nonce(counter: counter)
        var result = [UInt8](repeating: 0, count: body.count)
        var blockIndex = 1
        var offset = 0
        while offset < body.count {
            var block = [UInt8](repeating: 0, count: 16)
            block[0] = 1
            for index in 0..<13 { block[1 + index] = nonce[index] }
            block[15] = UInt8(blockIndex & 0xFF)
            let mask = AES128.encryptBlock(key: try sessionKeyOrThrow(), block: block)
            let count = min(16, body.count - offset)
            for index in 0..<count { result[offset + index] = body[offset + index] ^ mask[index] }
            offset += 16
            blockIndex += 1
        }
        return result
    }

    private func mac(counter: Int, plainFrame: [UInt8]) throws -> [UInt8] {
        let key = try sessionKeyOrThrow()
        let nonce = self.nonce(counter: counter)

        var block = [UInt8](repeating: 0, count: 16)
        block[0] = 0x59
        for index in 0..<13 { block[1 + index] = nonce[index] }
        block[15] = UInt8((plainFrame.count - 3) & 0xFF)
        var state = AES128.encryptBlock(key: key, block: block)

        var header = [UInt8](repeating: 0, count: 16)
        for index in 0..<min(3, plainFrame.count) { header[index] = plainFrame[index] }
        state = AES128.encryptBlock(key: key, block: Self.xor(state, header))

        var offset = 3
        while offset < plainFrame.count {
            var bodyBlock = [UInt8](repeating: 0, count: 16)
            let length = min(16, plainFrame.count - offset)
            for index in 0..<length { bodyBlock[index] = plainFrame[offset + index] }
            state = AES128.encryptBlock(key: key, block: Self.xor(state, bodyBlock))
            offset += 16
        }

        var a0 = [UInt8](repeating: 0, count: 16)
        a0[0] = 1
        for index in 0..<13 { a0[1 + index] = nonce[index] }
        a0[15] = 0
        let mask = AES128.encryptBlock(key: key, block: a0)

        return (0..<4).map { state[$0] ^ mask[$0] }
    }

    private func nonce(counter: Int) -> [UInt8] {
        var nonce = [UInt8](repeating: 0, count: 13)
        nonce[2] = UInt8((counter >> 8) & 0xFF)
        nonce[3] = UInt8(counter & 0xFF)
        if let authParameter {
            for index in 0..<8 { nonce[4 + index] = authParameter[index] }
        }
        return nonce
    }

    // MARK: - Helpers

    private func requireSession() throws {
        guard sessionKey != nil, authParameter != nil else {
            throw Failure.sessionNotEstablished
        }
    }

    private func sessionKeyOrThrow() throws -> [UInt8] {
        guard let sessionKey else { throw Failure.sessionNotEstablished }
        return sessionKey
    }

    private static func requireFrame(_ frame: [UInt8]) throws {
        guard frame.count >= 3, frame[0] == 0x5A, frame[1] == 0xA5 else {
            throw Failure.invalidFrame
        }
    }

    private static func keyFromDigest(_ digest: [UInt8]) -> [UInt8] {
        Array(digest.prefix(16))
    }

    private static func xor(_ left: [UInt8], _ right: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 { result[index] = left[index] ^ right[index] }
        return result
    }

    /// Android `ascii(String)`: one byte per code point, non-ASCII becomes '?'.
    private static func ascii(_ value: String) -> [UInt8] {
        value.unicodeScalars.map { $0.value <= 0x7F ? UInt8($0.value) : UInt8(ascii: "?") }
    }

    public static func randomBytes(_ length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        var generator = SystemRandomNumberGenerator()
        for index in 0..<length { bytes[index] = UInt8.random(in: 0...255, using: &generator) }
        return bytes
    }
}
