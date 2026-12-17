import Foundation

/// DIS stock recovery only. The caller owns the authenticated vehicle session and
/// operation lock; this sequencer has no Bluetooth or network access.
enum DISRestore {
    typealias Send = (UInt8, UInt8, [UInt8], Int, TimeInterval) throws -> [UInt8]

    enum Failure: LocalizedError {
        case size
        case shortAck(String)
        case rejected(String, UInt8)

        var errorDescription: String? {
            switch self {
            case .size: return "DIS 固件大小无效"
            case .shortAck(let stage): return "\(stage) 应答不完整；停止写入"
            case .rejected(let stage, let status): return "\(stage) 被拒绝（status=\(status)）；停止写入"
            }
        }
    }

    static func run(
        _ data: Data, entry: FirmwareCatalog.Entry, vehiclePrefix: String,
        send: Send, reboot: () throws -> Void,
        onStage: (String) -> Void, onProgress: (Int, Int) -> Void
    ) throws {
        _ = try FirmwareCatalog.verifiedRestore(data, entry: entry, vehiclePrefix: vehiclePrefix, board: .dis)
        try runTransport(data, send: send, reboot: reboot, onStage: onStage, onProgress: onProgress)
    }

    // Pure protocol sequencing, internal for injected offline transport tests.
    static func runTransport(
        _ data: Data, send: Send, reboot: () throws -> Void,
        onStage: (String) -> Void, onProgress: (Int, Int) -> Void
    ) throws {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else { throw Failure.size }
        let bytes = Array(data)
        let packetSize = 128
        let total = (bytes.count + packetSize - 1) / packetSize

        func status(_ cmd: UInt8, _ idx: UInt8, _ payload: [UInt8], _ label: String, _ timeout: TimeInterval) throws -> UInt8 {
            // Web DIS requests use no minimum index; actual BLE reply filtering is
            // owned by the authenticated adapter, not inferred from TFT layout.
            let ack = try send(cmd, idx, payload, -1, timeout)
            guard ack.count >= 7 else { throw Failure.shortAck(label) }
            return ack[6]
        }

        func require(_ code: UInt8, _ label: String) throws {
            guard code == 0 else { throw Failure.rejected(label, code) }
        }

        let begin = "DIS 开始恢复"
        onStage(begin)
        try require(status(NinebotFrames.cmdIAPBegin, 0, NinebotFrames.crcBytes(bytes.count), begin, 3), begin)
        onStage("DIS 传输固件")
        for i in 0..<total {
            let start = i * packetSize
            var chunk = Array(bytes[start..<min(start + packetSize, bytes.count)])
            chunk += repeatElement(0, count: packetSize - chunk.count)
            let stage = "DIS 第 \(i+1)/\(total) 包"
            var attempts = 0
            while true {
                let code = try status(NinebotFrames.cmdIAPWrite, UInt8(truncatingIfNeeded: i), chunk, stage, 5)
                if code == 5 && attempts < 3 {
                    attempts += 1
                    onStage("\(stage) 请求重传 \(attempts)/3")
                    continue
                }
                try require(code, stage)
                break
            }
            onProgress(i + 1, total)
        }
        let crc = "DIS 校验"
        onStage(crc)
        try require(status(NinebotFrames.cmdIAPCRC, 0, NinebotFrames.crcBytes(NinebotFrames.iapCRC(bytes)), crc, 5), crc)
        onStage("DIS 校验应答通过，发送重启")
        try reboot()
        onStage("重启指令已发送；请重新连接并核对版本")
    }
}
