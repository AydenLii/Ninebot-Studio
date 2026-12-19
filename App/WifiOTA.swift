import Foundation
import Network
import Darwin
import CryptoKit

// Protocol reference: EVWD1337/NinebotDebug, TftWifiOtaClient.java (MIT).
struct TFTError: LocalizedError {
    let message: String
    init(_ s: String) { message = s }
    var errorDescription: String? { message }
}

struct AccessPoint {
    let ssid: String
    let password: String
    let ip: String
    init(_ name:[UInt8], _ key:[UInt8], _ address:[UInt8]) throws {
        func ascii(_ bytes:[UInt8]) throws -> String {
            let raw = bytes.prefix { $0 != 0 }
            guard !raw.isEmpty, raw.allSatisfy({32...126 ~= $0}) else {throw TFTError("热点信息无效")}
            return String(decoding:raw,as:UTF8.self)
        }
        ssid = try ascii(name)
        password = try ascii(key)
        func isLocal(_ bytes: [UInt8]) -> Bool {
            guard bytes.count == 4, bytes[3] != 0, bytes[3] != 255 else { return false }
            return bytes[0] == 10 || bytes.starts(with: [192,168]) ||
                   (bytes[0] == 172 && (16...31).contains(bytes[1]))
        }
        let a = isLocal(address) ? address : Array(address.reversed())
        guard password.utf8.count == 8, isLocal(a) else { throw TFTError("仪表未提供有效的局域网地址或密码") }
        ip = a.map(String.init).joined(separator:".")
    }
}

// Blocking waits run only on a dedicated worker, never on main or the NW callback queue.
private final class Reply<T>: @unchecked Sendable {
    let sem = DispatchSemaphore(value:0)
    private let lock = NSLock()
    private var value:Result<T,Error>?
    func set(_ r:Result<T,Error>) {
        lock.lock(); defer {lock.unlock()}
        if value == nil {value=r; sem.signal()}
    }
    func wait(_ until:DispatchTime) throws -> T {
        guard sem.wait(timeout:until) == .success else {throw TFTError("Wi-Fi 通信超时")}
        lock.lock(); defer {lock.unlock()}
        return try value!.get()
    }
}

protocol TFTStream {
    func send(_ data:Data) throws
    func read(_ n:Int, until:DispatchTime) throws -> [UInt8]
}


struct LocalV4 {
    let ip:String
    let mask:String
    func matches(_ other:String) -> Bool {
        var a=in_addr(), b=in_addr(), m=in_addr()
        guard inet_pton(AF_INET,ip,&a)==1, inet_pton(AF_INET,other,&b)==1,
              inet_pton(AF_INET,mask,&m)==1, m.s_addr != 0 else {return false}
        return (a.s_addr & m.s_addr) == (b.s_addr & m.s_addr)
    }
    static func current() -> [LocalV4] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list)==0, let first=list else {return []}
        defer {freeifaddrs(first)}
        func text(_ addr:UnsafeMutablePointer<sockaddr>) -> String? {
            var buf = [CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
            guard getnameinfo(addr,socklen_t(addr.pointee.sa_len),&buf,socklen_t(buf.count),nil,0,NI_NUMERICHOST)==0 else {return nil}
            return String(cString:buf)
        }
        var rows=[LocalV4]()
        var cursor=list
        while let entry=cursor?.pointee {
            cursor=entry.ifa_next
            guard String(cString:entry.ifa_name)=="en0",let a=entry.ifa_addr,let m=entry.ifa_netmask,
                  a.pointee.sa_family==AF_INET,let ip=text(a),let mask=text(m) else {continue}
            rows.append(LocalV4(ip:ip,mask:mask))
        }
        return rows
    }
}

final class WifiChannel: TFTConnection, @unchecked Sendable {
    private let connection:NWConnection
    init(_ ap:AccessPoint) {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .wifi
        connection = NWConnection(host:NWEndpoint.Host(ap.ip),port:16868,using:p)
    }
    func open(report:@escaping @Sendable (String)->Void = {_ in}) throws {
        let done=Reply<Void>()
        let start=DispatchTime.now()
        let queue=DispatchQueue(label:"studio.tft.tcp")
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else {return}
            let path=self.connection.currentPath
            let denied=path?.unsatisfiedReason == .localNetworkDenied
            func reason(_ error:NWError) -> String {
                if denied {return "本地网络访问受限，请检查系统隐私权限"}
                switch error {
                case .posix(let code):
                    let detail:String
                    switch code {
                    case .ECONNREFUSED: detail="目标拒绝连接，端口未接受请求"
                    case .ENETDOWN: detail="接口或路径不可用 ENETDOWN"
                    case .ENETUNREACH: detail="网络不可达 ENETUNREACH"
                    case .EHOSTUNREACH,.EHOSTDOWN: detail="目标主机不可达或不可用"
                    case .EACCES,.EPERM: detail="系统限制访问，请核对本地网络权限"
                    case .ETIMEDOUT: detail="目标未及时响应"
                    default:detail=error.localizedDescription
                    }
                    return detail+" (POSIX \(code.rawValue))"
                default:return String(describing:error)
                }
            }
            switch state {
            case .ready:
                let ms=(DispatchTime.now().uptimeNanoseconds-start.uptimeNanoseconds)/1000000
                report("TCP 握手完成 · \(ms) ms")
                done.set(.success(()))
            case .waiting(let e):
                let message=reason(e)
                report("等待网络 · "+message)
            case .failed(let e): done.set(.failure(TFTError(reason(e))))
            case .cancelled: done.set(.failure(TFTError("TCP 已关闭")))
            default: break
            }
        }
        connection.pathUpdateHandler = { path in
            var line="路径 · "+String(describing:path.status)
            if path.usesInterfaceType(.wifi) {line+=" · Wi-Fi"}
            if path.status == .unsatisfied {
                line += path.unsatisfiedReason == .localNetworkDenied ? " · 本地网络权限受限" : " · "+String(describing:path.unsatisfiedReason)
            }
            report(line)
        }
        connection.start(queue:queue)
        do {try done.wait(.now()+15)}
        catch {
            if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                throw TFTError("请在设置 → 隐私与安全性 → 本地网络中允许 Ninebot Studio")
            }
            if (error as? TFTError)?.message=="Wi-Fi 通信超时" {
                throw TFTError("15 秒内未完成 TCP 握手。请核对热点、地址及仪表服务状态")
            }
            throw error
        }
    }
    func close(){connection.cancel()}
    deinit { close() }
    func send(_ data:Data) throws {
        let done = Reply<Void>()
        connection.send(content:data,completion:.contentProcessed{ e in
            if let e {done.set(.failure(e))} else {done.set(.success(()))}
        })
        try done.wait(.now()+10)
    }
    func read(_ n:Int, until:DispatchTime) throws -> [UInt8] {
        var buf:[UInt8]=[]
        while buf.count<n {
            let done = Reply<Data>()
            connection.receive(minimumIncompleteLength:1,maximumLength:n-buf.count){d,_,_,e in
                if let e {done.set(.failure(e))}
                else if let d, !d.isEmpty {done.set(.success(d))}
                else {done.set(.failure(TFTError("TCP 响应中断")))}
            }
            buf += try done.wait(until)
        }
        return buf
    }
}

enum WifiOTA {
    typealias F = NinebotFrames
    static func checksum(_ bytes:[UInt8]) -> [UInt8] {
        let sum = ~bytes.dropFirst(2).reduce(UInt16(0)) { $0 &+ UInt16($1) }
        return [UInt8(truncatingIfNeeded:sum),UInt8(sum >> 8)]
    }
    static func frame(_ cmd:UInt8,_ idx:Int,_ data:[UInt8]) -> Data {
        let b = F.boardPlainFrame(board:0x23,command:cmd,index:UInt8(idx),data:data)
        return Data(b + checksum(b))
    }
    static func ack(_ io:TFTStream,_ stage:String,_ timeout:Int) throws -> [UInt8] {
        let deadline = DispatchTime.now() + .seconds(timeout)
        for _ in 0..<16 {
            let h = try io.read(3,until:deadline)
            guard h.starts(with:[90,165]) else { throw TFTError(stage+" 包头异常") }
            let raw = h + (try io.read(6+Int(h[2]),until:deadline))
            let body = Array(raw.dropLast(2))
            guard raw.suffix(2).elementsEqual(checksum(body)) else {throw TFTError(stage+" 响应校验失败")}
            guard body[3]==0x23, body[4]==0x3e, body[5]==11 else {continue}
            guard body[6]==0 else {throw TFTError(stage+" 被拒绝，status="+String(body[6]))}
            return Array(body.dropFirst(7))
        }
        throw TFTError(stage+" 未收到仪表应答")
    }
    static func run(_ io:TFTStream, _ image:Data, update:(String,Int)->Void) throws {
        guard !image.isEmpty, image.count<=33554432 else {throw TFTError("文件大小无效")}
        let bytes = Array(image)
        let digest = Array(Insecure.MD5.hash(data:image))
        let count = (image.count+127)/128
        update("BEGIN · 申请升级",0)
        try io.send(frame(7,0,F.intLE(bytes.count)+digest))
        let info = try ack(io,"BEGIN",8)
        let requested = F.readUnsignedShortLE(info,1)
        let window = (1...255).contains(requested) ? requested : 128
        let resume = info.count>=7 ? F.readIntLE(info,3) : -1
        guard resume >= -1, resume < count else {throw TFTError("断点超出文件范围")}
        var start = resume+1
        update("窗口 \(window) · 起始包 \(start)",0)
        while start<count {
            let end = min(count, (start/window+1)*window)
            var batch = Data()
            for i in start..<end {
                batch.append(frame(8,i%window,Array(bytes[i*128..<min(bytes.count,(i+1)*128)])))
                if (i-start+1)%4==0 || i+1==end {try io.send(batch);batch.removeAll(keepingCapacity:true)}
            }
            let result = try ack(io,"WRITE 包 \(end)",10)
            if result.count>=4 && F.readIntLE(result,0) != end-1 {throw TFTError("应答包序号不一致，停止传输")}
            start=end
            update("已确认 \(end) / \(count) 包",min(99,end*100/count))
        }
        update("VERIFY · 等待仪表校验",99)
        try io.send(frame(9,0,F.crcBytes(F.iapCRC(bytes))))
        _ = try ack(io,"VERIFY",20)
        try io.send(frame(10,0,[]))
        update("校验通过，已发重启指令。请核对仪表。",100)
    }
}
