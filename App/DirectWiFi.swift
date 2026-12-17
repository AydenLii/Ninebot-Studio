import Foundation
import Darwin

protocol TFTConnection: TFTStream, AnyObject, Sendable {
    func open(report:@escaping @Sendable (String)->Void) throws
    func close()
}

// One owner at a time: connection worker, then main actor, then OTA worker.
// The UI relinquishes the handle before a write. Never reconnect inside a write.
final class DirectWiFi: TFTConnection, @unchecked Sendable {
    private let local:LocalV4
    private let destination:String
    private let index:UInt32
    private let port:UInt16
    private var fd:Int32 = -1

    init(_ ap:AccessPoint, local:LocalV4) {
        self.local=local
        destination=ap.ip
        index=if_nametoindex("en0")
        port=16868
    }
    #if os(macOS)
    init(testPort:UInt16) {
        local=LocalV4(ip:"127.0.0.1",mask:"255.0.0.0")
        destination="127.0.0.1"
        index=if_nametoindex("lo0")
        port=testPort
    }
    #endif
    deinit { close() }
    func close(){
        if fd >= 0 { _=Darwin.close(fd); fd = -1 }
    }
    static func failure(_ stage:String, _ code:Int32) -> TFTError {
        let detail:String
        switch code {
        case ENETDOWN: detail="接口或路径不可用 ENETDOWN"
        case ENETUNREACH: detail="网络不可达 ENETUNREACH"
        case EHOSTUNREACH: detail="无法到达目标主机 EHOSTUNREACH"
        case EHOSTDOWN: detail="目标主机不可用 EHOSTDOWN"
        case EADDRNOTAVAIL: detail="本机 Wi-Fi 地址已变化或不可用"
        case EACCES, EPERM: detail="系统限制访问，请核对本地网络权限或网络策略"
        case ECONNREFUSED: detail="连接被拒绝 ECONNREFUSED"
        case ETIMEDOUT: detail="等待超时 ETIMEDOUT"
        default: detail=String(cString:strerror(code))
        }
        return TFTError("\(stage) · \(detail) (POSIX \(code))")
    }
    private func address(_ ip:String,_ port:UInt16,_ body:(UnsafePointer<sockaddr>,socklen_t)->Int32) throws -> Int32 {
        var a=sockaddr_in()
        a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family=sa_family_t(AF_INET)
        a.sin_port=port.bigEndian
        guard inet_pton(AF_INET,ip,&a.sin_addr)==1 else {throw TFTError("IPv4 地址无效")}
        return withUnsafePointer(to:&a){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){body($0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
    }
    private func wait(_ event:Int32,until:DispatchTime,stage:String) throws {
        var p=pollfd(fd:fd,events:Int16(event),revents:0)
        while true {
            let now=DispatchTime.now().uptimeNanoseconds
            guard now<until.uptimeNanoseconds else {throw TFTError(stage+" · 到达应用等待期限")}
            let ms=Int32(clamping:(until.uptimeNanoseconds-now+999999)/1000000)
            let n=Darwin.poll(&p,1,ms)
            if n<0 && errno==EINTR {continue}
            if n<0 {throw Self.failure(stage,errno)}
            if n==0 {throw TFTError(stage+" · 到达应用等待期限，未收到明确答复")}
            var error:Int32=0
            var size=socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd,SOL_SOCKET,SO_ERROR,&error,&size) != 0 {throw Self.failure(stage,errno)}
            if error != 0 {throw Self.failure(stage,error)}
            guard p.revents & Int16(event) != 0 else {throw TFTError(stage+" · 对端断开或接口失效")}
            return
        }
    }
    func open(report:@escaping @Sendable (String)->Void) throws {
        guard fd<0,index>0,local.matches(destination) else {throw TFTError("接口或目标网段不可用")}
        fd=Darwin.socket(AF_INET,SOCK_STREAM,IPPROTO_TCP)
        guard fd>=0 else {throw Self.failure("socket",errno)}
        var bound=index
        var on:Int32=1
        let len=socklen_t(MemoryLayout<Int32>.size)
        guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&on,len)==0,
              fcntl(fd,F_SETFL,O_NONBLOCK)==0 else {throw Self.failure("socket 配置",errno)}
        guard setsockopt(fd,IPPROTO_IP,IP_BOUND_IF,&bound,len)==0 else {throw Self.failure("绑定接口",errno)}
        guard try address(local.ip,0,{Darwin.bind(fd,$0,$1)})==0 else {throw Self.failure("绑定本机地址",errno)}
        report("已绑定 Wi-Fi 接口 #\(index) · \(local.ip)")
        let start=DispatchTime.now()
        let ret=try address(destination,port,{Darwin.connect(fd,$0,$1)})
        if ret != 0 {
            let code=errno
            guard code==EINPROGRESS else {throw Self.failure("connect",code)}
            try wait(POLLOUT,until:start+12,stage:"TCP 握手")
        }
        report("直连握手完成 · \((DispatchTime.now().uptimeNanoseconds-start.uptimeNanoseconds)/1000000) ms")
    }
    func send(_ data:Data) throws {
        let deadline=DispatchTime.now()+10
        try data.withUnsafeBytes { (b:UnsafeRawBufferPointer) in
            var offset=0
            while offset<b.count {
                try wait(POLLOUT,until:deadline,stage:"TCP 发送")
                let n=Darwin.send(fd,b.baseAddress!.advanced(by:offset),b.count-offset,0)
                if n<0 && (errno==EINTR || errno==EAGAIN) {continue}
                if n<0 {throw Self.failure("send",errno)}
                guard n>0 else {throw TFTError("发送中断")}
                offset+=n
            }
        }
    }
    func read(_ n:Int,until:DispatchTime) throws -> [UInt8] {
        var bytes=[UInt8](repeating:0,count:n)
        try bytes.withUnsafeMutableBytes { b in
            var offset=0
            while offset<n {
                try wait(POLLIN,until:until,stage:"TCP 接收")
                let got=Darwin.recv(fd,b.baseAddress!.advanced(by:offset),n-offset,0)
                if got<0 && (errno==EINTR || errno==EAGAIN) {continue}
                if got<0 {throw Self.failure("recv",errno)}
                guard got>0 else {throw TFTError("TCP 对端已断开")}
                offset+=got
            }
        }
        return bytes
    }
}
