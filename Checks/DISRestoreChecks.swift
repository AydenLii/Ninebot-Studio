import Foundation

func disRestoreChecks() throws {
    let payload = Data(repeating: 42, count: 129)
    func ack(_ code: UInt8) -> [UInt8] { [0,0,0,0,0,0,code] }
    var commands: [UInt8] = []
    var indexes: [UInt8] = []
    var progress: [Int] = []
    var reboots = 0
    try DISRestore.runTransport(payload, send: { command, index, bytes, ackIndex, timeout in
        commands.append(command)
        precondition(ackIndex == -1)
        switch command {
        case NinebotFrames.cmdIAPBegin:
            precondition(bytes == [129,0,0,0] && timeout == 3)
        case NinebotFrames.cmdIAPWrite:
            indexes.append(index)
            precondition(bytes.count == 128 && bytes[0] == 42)
            precondition(index == 0 ? bytes.last == 42 : bytes.last == 0)
            if indexes.count == 1 { return ack(5) }
        case NinebotFrames.cmdIAPCRC:
            precondition(bytes == [213,234,255,255])
        default: preconditionFailure("unexpected command")
        }
        return ack(0)
    }, reboot: { reboots += 1 }, onStage: { _ in }, onProgress: { n,total in
        precondition(total == 2)
        progress.append(n)
    })
    precondition(commands == [7,8,8,8,9] && indexes == [0,0,1] && progress == [1,2] && reboots == 1)
    enum SimFailure: Error { case timeout }
    for code in [UInt8(5),11,255] {
        var writes = 0
        do {
            try DISRestore.runTransport(payload, send: { cmd,_,_,_,_ in
                if cmd == 7 { return ack(0) }
                precondition(cmd == 8)
                writes += 1
                if code == 255 { throw SimFailure.timeout }
                return ack(code)
            }, reboot: { preconditionFailure("reboot after failure") }, onStage: { _ in }, onProgress: { _,_ in preconditionFailure("invalid progress") })
            preconditionFailure("operation accepted")
        } catch {
            precondition(writes == (code == 5 ? 4 : 1))
        }
    }
    do {
        try DISRestore.runTransport(payload, send: { cmd,_,_,_,_ in cmd == 9 ? [] : ack(0) },
            reboot: { preconditionFailure("reboot after invalid CRC reply") }, onStage: { _ in }, onProgress: { _,_ in })
        preconditionFailure("invalid CRC reply accepted")
    } catch DISRestore.Failure.shortAck { }
    do {
        try DISRestore.run(payload, entry: FirmwareCatalog.entries[0], vehiclePrefix: "0WDA",
            send: { _,_,_,_,_ in preconditionFailure("invalid image sent") },
            reboot: { preconditionFailure("reboot before transfer") }, onStage: { _ in }, onProgress: { _,_ in })
        preconditionFailure("invalid image accepted")
    } catch FirmwareCatalog.Failure.unexpectedLength { }
    print("DIS restore: exact phases, zero-padding, retries, failure stops and stock gate passed")
}
