import Foundation

/// Optional BLE TFT stock path. Separate from DirectWiFi and strictly catalog-gated.
enum TFTStockRestore {
    typealias NoWait = (UInt8, UInt8, [UInt8]) throws -> Void

    enum Failure: LocalizedError {
        case invalid(String)
        case rejected(String, UInt8)
        var errorDescription: String? {
            switch self {
            case .invalid(let stage): return "TFT \(stage) 数据或应答不符；已停止"
            case .rejected(let stage, let code): return "TFT \(stage) 被拒绝（status=\(code)）；已停止"
            }
        }
    }

    static func run(
        _ data: Data, entry: FirmwareCatalog.Entry, vehiclePrefix: String,
        send: DISRestore.Send, sendNoWait: NoWait,
        onStage: (String) -> Void, onProgress: (Int, Int) -> Void
    ) throws {
        _ = try FirmwareCatalog.verifiedRestore(data, entry: entry, vehiclePrefix: vehiclePrefix, board: .tft)
        try runTransport(data, send: send, sendNoWait: sendNoWait, pace: {
            Thread.sleep(forTimeInterval: NinebotFrames.tftSmallPacketInterval)
        }, onStage: onStage, onProgress: onProgress)
    }

    static func runTransport(
        _ data: Data, send: DISRestore.Send, sendNoWait: NoWait, pace: () -> Void,
        onStage: (String) -> Void, onProgress: (Int, Int) -> Void
    ) throws {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else { throw Failure.invalid("固件") }
        let bytes = Array(data)
        let width = NinebotFrames.tftIAPLength
        let total = (bytes.count + width - 1) / width
        func response(_ ack: [UInt8], _ stage: String) throws -> (UInt8, [UInt8]) {
            guard ack.count >= 7 else { throw Failure.invalid(stage) }
            return (ack[6], Array(ack.dropFirst(7)))
        }
        func require(_ code: UInt8, _ stage: String) throws {
            guard code == 0 else { throw Failure.rejected(stage, code) }
        }
        func readSignedIndex(_ p: [UInt8], _ offset: Int) -> Int {
            Int(Int32(truncatingIfNeeded: NinebotFrames.readIntLE(p, offset)))
        }

        onStage("TFT 蓝牙：开始")
        let begin = NinebotFrames.crcBytes(bytes.count) + MD5.hash(bytes)
        let (startCode, header) = try response(
            send(NinebotFrames.cmdIAPBegin, 0, begin, -1, NinebotFrames.tftBeginTimeout), "开始"
        )
        try require(startCode, "开始")
        let grouped = header.count >= 3
        let groupSize = grouped ? Int(header[1]) | (Int(header[2]) << 8) : 0
        var index = 0
        if grouped, header.count >= 7, header[6] & 0x80 == 0 {
            let resume = readSignedIndex(header, 3)
            guard resume >= 0, resume < total else { throw Failure.invalid("断点索引") }
            if resume > 0 { index = resume + 1 }
        }

        var retries = 0
        while index < total {
            let start = index * width
            let chunk = Array(bytes[start..<min(start + width, bytes.count)])
            let indexField = UInt8(truncatingIfNeeded: grouped ? (groupSize > 0 ? index % groupSize : 0) : index)
            let ackRequired = !grouped || groupSize == 0 || (index + 1) % groupSize == 0 || index == total - 1
            if ackRequired {
                let minimum = grouped && groupSize > 0 ? max(0, index - groupSize + 1) : index
                let stage = "第 \(index + 1)/\(total) 包"
                let (code, payload) = try response(
                    send(NinebotFrames.cmdIAPWrite, indexField, chunk, minimum, NinebotFrames.tftWriteTimeout), stage
                )
                let acknowledged = payload.count >= 4 ? readSignedIndex(payload, 0) : nil
                if code == 5 && retries < 3 {
                    let first = grouped && groupSize > 0 ? index - index % groupSize : index
                    if let acknowledged, acknowledged >= first - 1, acknowledged < index {
                        index = acknowledged + 1
                    } else {
                        index = first
                    }
                    retries += 1
                    onStage("TFT \(stage) 请求重传 \(retries)/3")
                    continue
                }
                try require(code, stage)
                if let acknowledged, acknowledged < minimum || acknowledged > index {
                    throw Failure.invalid(stage)
                }
                retries = 0
                onProgress(index + 1, total)
            } else {
                try sendNoWait(NinebotFrames.cmdIAPWrite, indexField, chunk)
            }
            index += 1
            if index < total { pace() }
        }

        onStage("TFT 蓝牙：校验")
        let crc = NinebotFrames.crcBytes(NinebotFrames.iapCRC(bytes))
        let (crcCode, _) = try response(
            send(NinebotFrames.cmdIAPCRC, 0, crc, -1, NinebotFrames.tftCRCTimeout), "校验"
        )
        try require(crcCode, "校验")
        try sendNoWait(NinebotFrames.cmdIAPReset, 0, [])
        onStage("重启指令已发送；请重新连接并核对版本")
    }
}
