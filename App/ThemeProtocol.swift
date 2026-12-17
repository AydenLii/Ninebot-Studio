import Foundation
import Darwin

private extension Data {
    func word(_ i:Int)->Int { Int(self[i]) | Int(self[i+1]) << 8 }
    func number(_ i:Int)->Int { word(i) | word(i+2) << 16 }
    mutating func put(_ x:Int) {
        var n=UInt32(truncatingIfNeeded:x).littleEndian
        Swift.withUnsafeBytes(of:&n){ append(contentsOf:$0) }
    }
    func label(_ range:Range<Int>)->String {
        String(decoding:self[range].prefix{$0 != 0},as:UTF8.self)
            .components(separatedBy:.controlCharacters).joined()
    }
    var themeCRC:Int {
        var n=UInt32.max
        for b in self {
            n ^= UInt32(b)
            for _ in 0..<8 { n = (n >> 1) ^ (n & 1 == 1 ? 0xedb88320 : 0) }
        }
        return Int(~n)
    }
}

struct ThemePackage {
    let bytes:Data, slug:String, title:String, crc:Int
    init(_ data:Data) throws {
        guard (129...393216).contains(data.count), data.starts(with:"NTM1".utf8),
              data.word(4)==128,data.word(6)==1,data.number(8)==data.count,
              data.word(20)==854,data.word(22)==480 else {
            throw TFTError(data.count > 393216 ? "这版 App 只支持 384 KB 以内的主题。请先用较小的文件。" : "打不开这个主题。请选择适用于 854 × 480 仪表的 .ntm 文件。")
        }
        var header=Data(data.prefix(128))
        header.replaceSubrange(16..<20,with:[0,0,0,0])
        guard header.themeCRC==data.number(16),data.dropFirst(128).themeCRC==data.number(12)
        else {throw TFTError("这个主题文件没通过检查，可能没下完整。请重新下载。")}
        slug=data.label(28..<48)
        guard !slug.isEmpty,slug.utf8.elementsEqual(data[28..<48].prefix{$0 != 0}) else {throw TFTError("主题标识无效")}
        let name=data.label(48..<80)
        title=name.isEmpty ? slug:name
        bytes=data
        crc=data.themeCRC
    }
}

struct ThemeSlot:Identifiable,Equatable {
    let id:Int, size:Int, crc:Int, slug:String, title:String
    func matches(_ pack:ThemePackage)->Bool {
        size==pack.bytes.count && crc==pack.crc && slug==pack.slug
    }
}
struct ThemeCatalog:Equatable {
    let active:Int, sequence:Int, slots:[ThemeSlot]
}
enum ThemeAction {
    case read, upload(ThemePackage,Bool), select(Int), remove(Int)
}
protocol ThemeTransport {
    func exchange(_ request:Data, timeout:Int) throws ->Data
}

// MTH1 v1. UDP datagrams are unframed. Only replay reads and identical DATA requests.
final class ThemeClient {
    let transport:ThemeTransport
    private var sequence=Int.random(in:1...0x3fffffff)
    init(_ transport:ThemeTransport){self.transport=transport}
    private func rpc(_ op:UInt8,_ slot:Int=0,_ offset:Int=0,_ length:Int=0,_ crc:Int=0,_ body:Data=Data()) throws ->Data {
        sequence+=1
        var q=Data([77,84,72,49,1,op,UInt8(slot),0])
        for n in [sequence,offset,length,crc]{q.put(n)}
        q.append(body)
        let repeatable=op==1 || op==2 || op==17
        let r:Data
        var retries=repeatable ? 3:0
        while true {
            try Task.checkCancellation()
            do {r=try transport.exchange(q,timeout:repeatable ? 900:14000);break}
            catch is ThemeTimeout {
                guard retries>0 else {throw TFTError("主题服务超时 · 指令 \(op)，请重新读取目录确认")}
                retries-=1
            }
        }
        guard r.count>=24,r.prefix(5)==q.prefix(5),r[5]==(op|128),r.number(8)==sequence else {throw TFTError("主题响应头或请求编号不匹配")}
        let reasons=["","请求无效或目录已变化","车辆移动中","槽位已满","存储错误","CRC 错误","主题格式不支持","固件升级中"]
        let status=Int(r[7])
        if status != 0 { throw TFTError("仪表拒绝 · \(op)/\(status) · "+(status<reasons.count ? reasons[status]:"未知状态")) }
        return r
    }
    private func list() throws ->ThemeCatalog {
        let first=try rpc(2,0,0,4)
        var data=Data(first.dropFirst(24))
        guard [256,512].contains(data.count),first.number(16)==data.count else {throw TFTError("目录长度异常")}
        if data.count==256 {
            let second=try rpc(2,0,4,4)
            guard second.count==280,second.number(16)==256,first.number(20)==second.number(20),first[6]==second[6]
            else {throw TFTError("分页目录变化，请刷新")}
            data.append(second.dropFirst(24))
        }
        var slots=[ThemeSlot]()
        for i in 0..<8 {
            let p=i*64
            if data[p]==0 {continue}
            let slug=data.label(p+12..<p+32), name=data.label(p+32..<p+64)
            slots.append(ThemeSlot(id:i,size:data.number(p+4),crc:data.number(p+8),slug:slug,title:name.isEmpty ? slug:name))
        }
        let active=Int(first[6])
        guard active==255 || slots.contains(where:{$0.id==active}) else {throw TFTError("当前主题槽位异常")}
        return ThemeCatalog(active:active,sequence:first.number(20),slots:slots)
    }
    func run(_ action:ThemeAction,expected:ThemeCatalog?,progress:(Int)->Void) throws ->ThemeCatalog {
        let hello=try rpc(1)
        guard hello.number(16)==1 else {throw TFTError("仪表主题协议版本不支持")}
        let before=try list()
        if case .read=action {return before}
        guard before==expected else {throw TFTError("目录已变化，请刷新后再操作")}
        switch action {
        case .read:return before
        case .select(let id),.remove(let id):
            let remove:Bool
            if case .remove=action {remove=true} else {remove=false}
            let entry=before.slots.first{$0.id==id}
            guard id != before.active,entry != nil || (id==255 && !remove) else {throw TFTError("请先切换到其他主题或刷新目录")}
            _=try rpc(remove ? 33:32,id,entry==nil ? 0:before.sequence,entry==nil ? 0:1,entry?.crc ?? 0)
            let after=try list()
            guard remove ? !after.slots.contains(where:{$0.id==id}) : after.active==id else {throw TFTError("操作结果未确认，请刷新目录")}
            return after
        case .upload(let pack,let activate):
            let size=pack.bytes.count
            guard before.slots.count<8,hello.number(12)==0 || hello.number(12)>=size else {throw TFTError("没有空槽或文件超过仪表上限")}
            guard !before.slots.contains(where:{$0.matches(pack)}) else {throw TFTError("已安装相同主题，请直接切换")}
            var slug=Data(pack.slug.utf8)
            slug.append(Data(count:20-slug.count))
            let start=try rpc(16,activate ? 1:0,0,size,pack.crc,slug)
            let id=Int(start[6])
            guard id<8,!before.slots.contains(where:{$0.id==id}) else {throw TFTError("未分配空槽，已停止")}
            var off=0,last=0
            while off<size {
                let end=min(size,off+384)
                let chunk=pack.bytes.subdata(in:off..<end)
                let ack=try rpc(17,id,off,chunk.count,chunk.themeCRC,chunk)
                guard Int(ack[6])==id,ack.number(12)==end else {throw TFTError("主题分包确认异常 · \(off)")}
                off=end
                let pct=off*99/size
                if pct != last {last=pct;progress(pct)}
            }
            let commit=try rpc(18,id,0,0,pack.crc)
            guard commit.number(12)==id else {throw TFTError("提交槽位未确认，请刷新目录")}
            let after=try list()
            guard after.slots.contains(where:{$0.id==id && $0.matches(pack)}),!activate || after.active==id else {throw TFTError("安装或启用结果未确认，请刷新目录")}
            progress(100)
            return after
        }
    }
}

struct ThemeTimeout:Error {}
final class ThemeUDP:ThemeTransport {
    private let fd:Int32
    init(ip:String,local:LocalV4,interface:String="en0",port:UInt16=16869) throws {
        var index=if_nametoindex(interface)
        guard index>0,local.matches(ip) else {throw TFTError("请先加入仪表热点")}
        let s=socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)
        guard s>=0 else {throw DirectWiFi.failure("UDP",errno)}
        func endpoint(_ host:String,_ port:UInt16,_ connectPeer:Bool)->Int32 {
            var a=sockaddr_in()
            a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=sa_family_t(AF_INET);a.sin_port=port.bigEndian
            guard inet_pton(AF_INET,host,&a.sin_addr)==1 else {return -1}
            let size=socklen_t(a.sin_len)
            return withUnsafePointer(to:&a){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){
                connectPeer ? Darwin.connect(s,$0,size):Darwin.bind(s,$0,size)
            }}
        }
        guard setsockopt(s,IPPROTO_IP,IP_BOUND_IF,&index,4)==0,endpoint(local.ip,0,false)==0,endpoint(ip,port,true)==0 else {
            let e=errno;Darwin.close(s);throw DirectWiFi.failure("主题 Wi-Fi 直连",e)
        }
        fd=s
    }
    deinit {Darwin.close(fd)}
    func exchange(_ request:Data,timeout:Int) throws ->Data {
        guard request.withUnsafeBytes({Darwin.send(fd,$0.baseAddress,$0.count,MSG_DONTWAIT)})==request.count else {throw DirectWiFi.failure("主题发送",errno)}
        let deadline=DispatchTime.now()+DispatchTimeInterval.milliseconds(timeout)
        var buf=[UInt8](repeating:0,count:2048)
        while true {
            try Task.checkCancellation()
            let now=DispatchTime.now().uptimeNanoseconds
            guard now<deadline.uptimeNanoseconds else {throw ThemeTimeout()}
            var p=pollfd(fd:fd,events:Int16(POLLIN),revents:0)
            let n=poll(&p,1,Int32(min(200,(deadline.uptimeNanoseconds-now)/1000000+1)))
            if n==0 || (n<0 && errno==EINTR) {continue}
            guard n>0 else {throw DirectWiFi.failure("主题等待",errno)}
            let count=Darwin.recv(fd,&buf,2048,MSG_DONTWAIT)
            if count<0 && (errno==EAGAIN || errno==EINTR) {continue}
            guard count>=0 else {throw DirectWiFi.failure("主题接收",errno)}
            if count>=24 && buf[8..<12].elementsEqual(request[8..<12]) {return Data(buf.prefix(count))}
        }
    }
}
