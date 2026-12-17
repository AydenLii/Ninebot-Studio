import Foundation
import Darwin

private final class MockDash:ThemeTransport {
    var active:UInt8=255,installed=false,seq=12,upload=Data(),lost:Data?,activate=false
    var corrupt=false,badPage=false,deny=false
    func exchange(_ q:Data,timeout:Int)throws->Data {
        precondition(q.starts(with:[77,84,72,49,1]))
        func get(_ i:Int)->Int { (0..<4).reduce(0){$0 | Int(q[i+$1]) << (8*$1)} }
        var r=Data(q.prefix(24));r[5]|=128
        func set(_ i:Int,_ value:Int){for j in 0..<4 {r[i+j]=UInt8(truncatingIfNeeded:value>>(8*j))}}
        switch q[5] {
        case 1:set(12,393216);set(16,1)
        case 2:
            precondition(get(16)==4)
            r[6]=active;set(12,0);set(16,256);set(20,seq+(badPage && get(12)==4 ? 1:0))
            r.append(Data(count:256))
            if installed && get(12)==4 {
                r[24]=1;set(28,377384);set(32,0xdc8036ff)
                r.replaceSubrange(36..<88,with:upload[28..<80])
            }
        case 16:
            precondition(q.count==44 && q[6]<2 && get(16)==377384 && get(20)==0xdc8036ff)
            activate=q[6]==1;r[6]=4;upload=Data()
        case 17:
            if lost==nil {lost=q;throw ThemeTimeout()}
            if upload.isEmpty {precondition(q==lost)}
            precondition(q[6]==4 && get(12)==upload.count && get(16)==q.count-24 && q.count<=408)
            upload.append(q.dropFirst(24));set(12,upload.count+(corrupt ? 1:0))
        case 18:
            precondition(q[6]==4 && get(20)==0xdc8036ff && upload.count==377384)
            installed=true;seq+=1;if activate {active=4};r[6]=active;set(12,4)
        case 32,33:
            if deny {r[7]=2;return r}
            if q[6]==4 {precondition(get(12)==seq && get(16)==1 && get(20)==0xdc8036ff)}
            if q[5]==33 {precondition(active != 4);installed=false} else {active=q[6]}
            seq+=1
        default:fatalError()
        }
        return r
    }
}
func checkThemes() throws {
    let data=try Data(contentsOf:URL(fileURLWithPath:"Resources/eva_system01.ntm"))
    let pack=try ThemePackage(data)
    precondition(pack.slug=="eva_system01" && pack.crc==0xdc8036ff)
    for i in [0,7,20,43,200] {
        var damaged=data;damaged[i]^=1
        precondition((try? ThemePackage(damaged))==nil)
    }
    let dash=MockDash(),c=ThemeClient(dash)
    var cat=try c.run(.read,expected:nil){_ in}
    func reject(_ action:ThemeAction){precondition((try? c.run(action,expected:cat){_ in})==nil)}
    dash.badPage=true;reject(.read);dash.badPage=false
    var progress=0
    cat=try c.run(.upload(pack,true),expected:cat){progress=$0}
    precondition(progress==100 && dash.upload==data && cat.active==4)
    reject(.remove(4));reject(.remove(255));reject(.upload(pack,false))
    cat=try c.run(.select(255),expected:cat){_ in}
    dash.deny=true;reject(.select(4));dash.deny=false
    cat=try c.run(.select(4),expected:cat){_ in}
    cat=try c.run(.select(255),expected:cat){_ in}
    dash.seq+=1;reject(.remove(4));dash.seq-=1
    cat=try c.run(.remove(4),expected:cat){_ in}
    precondition(cat.slots.isEmpty)
    dash.lost=nil;dash.corrupt=true;reject(.upload(pack,false))
    precondition(!dash.installed)
    print("PASS EVA CRC, 2 pages, upload + lost ACK, select, delete, stale catalog, rejection, bad offset")

    let s=socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP)
    defer {Darwin.close(s)}
    var addr=sockaddr_in()
    addr.sin_len=16;addr.sin_family=UInt8(AF_INET);addr.sin_addr.s_addr=inet_addr("127.0.0.1")
    var len:socklen_t=16
    withUnsafeMutablePointer(to:&addr){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){
        precondition(bind(s,$0,len)==0 && getsockname(s,$0,&len)==0)
    }}
    let sender=try ThemeUDP(ip:"127.0.0.1",local:LocalV4(ip:"127.0.0.1",mask:"255.0.0.0"),interface:"lo0",port:UInt16(bigEndian:addr.sin_port))
    DispatchQueue.global().async {
        var peer=sockaddr(),l:socklen_t=16,buf=[UInt8](repeating:0,count:24)
        precondition(recvfrom(s,&buf,24,0,&peer,&l)==24)
        buf[8]=9;_ = sendto(s,&buf,24,0,&peer,l)
        buf[8]=0;_ = sendto(s,&buf,24,0,&peer,l)
    }
    let reply=try sender.exchange(Data(count:24),timeout:1000)
    precondition(reply==Data(count:24))
    print("PASS real loopback UDP, ignores stale reply")
}
