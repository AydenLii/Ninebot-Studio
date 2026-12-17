import Foundation

func tftStockRestoreChecks() throws {
    let payload = Data(repeating: 42, count: 257)
    func ack(_ status: UInt8, _ data: [UInt8] = []) -> [UInt8] { [0,0,0,0,0,0,status] + data }
    var events: [(UInt8, UInt8)] = []
    var rejectedOnce = false
    var progress: [Int] = []
    try TFTStockRestore.runTransport(payload, send: { cmd, idx, bytes, minimum, _ in
        events.append((cmd, idx))
        switch cmd {
        case 7:
            precondition(bytes == [1,1,0,0] + MD5.hash(Array(payload)) && minimum == -1)
            return ack(0, [0,2,0])
        case 8:
            if idx == 1 {
                precondition(bytes.count == 128 && minimum == 0)
                if !rejectedOnce { rejectedOnce = true; return ack(5) }
                return ack(0, [1,0,0,0])
            }
            precondition(bytes == [42] && minimum == 1)
            return ack(0, [2,0,0,0])
        case 9: return ack(0)
        default: preconditionFailure("unexpected command")
        }
    }, sendNoWait: { cmd, idx, _ in events.append((cmd, idx)) }, pace: {},
       onStage: { _ in }, onProgress: { n,_ in progress.append(n) })
    precondition(events.map { $0.0 } == [7,8,8,8,8,8,9,10])
    precondition(events.map { $0.1 } == [0,0,1,0,1,0,0,0])
    precondition(progress == [2,3])

    for header in [ack(11), ack(0, [0,2,0,99,0,0,0])] {
        var count = 0
        do {
            try TFTStockRestore.runTransport(payload, send: { cmd,_,_,_,_ in
                precondition(cmd == 7); count += 1; return header
            }, sendNoWait: { _,_,_ in preconditionFailure("wrote after bad BEGIN") }, pace: {},
            onStage: { _ in }, onProgress: { _,_ in preconditionFailure("advanced after bad BEGIN") })
            preconditionFailure("bad BEGIN accepted")
        } catch { precondition(count == 1) }
    }
    do {
        try TFTStockRestore.run(payload, entry: FirmwareCatalog.entries.last!, vehiclePrefix: "0WDA",
            send: { _,_,_,_,_ in preconditionFailure("invalid image sent") },
            sendNoWait: { _,_,_ in preconditionFailure("invalid image sent") },
            onStage: { _ in }, onProgress: { _,_ in })
        preconditionFailure("invalid image accepted")
    } catch FirmwareCatalog.Failure.unexpectedLength {}
    print("TFT stock BLE: grouped writes, retry, resume range, status 11 stop and stock gate passed")
}
