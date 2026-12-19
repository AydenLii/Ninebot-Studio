import Foundation
for path in CommandLine.arguments.dropFirst() {
    var bytes = try Data(contentsOf:URL(fileURLWithPath:path))
    let result = try Inspection.check(bytes,name:path)
    precondition(result.matches)
    print(result.title,result.id)
    bytes[bytes.count-1] ^= 1
    let altered = try? Inspection.check(bytes,name:path)
    precondition(altered?.matches != true)
    precondition((try? Inspection.check(bytes.prefix(12),name:path)) == nil)
}
precondition((try? Inspection.check(Data(),name:"empty")) == nil)
print("PASS")
precondition(VehicleModelCatalog.isVehicleCandidate("2PDE0000001234"))
precondition(VehicleModelCatalog.isVehicleCandidate("2PDA00000001234"))
precondition(!VehicleModelCatalog.isVehicleCandidate("NBNavi00000000"))
let ap = try AccessPoint(Array("Demo".utf8),Array("12345678".utf8),[1,1,168,192])
precondition(ap.ip == "192.168.1.1")
final class Mock:TFTStream {
    var inbox=[UInt8]()
    var commands=[UInt8]()
    var reject:UInt8=0
    var corrupt=false
    var pieces=[Int]()
    var resume:Int = -1
    var badIndex=false
    func send(_ data:Data) throws {
        var all=Array(data)
        while !all.isEmpty {
            let n=Int(all[2])
            let packet=Array(all.prefix(n+9))
            precondition(packet.suffix(2).elementsEqual(WifiOTA.checksum(Array(packet.dropLast(2)))))
            all.removeFirst(n+9)
            let cmd=packet[5];commands.append(cmd)
            var payload=[UInt8]()
            if cmd==7 {payload=[0,2,0]+NinebotFrames.intLE(resume)}
            if cmd==8 {
                pieces.append(n)
                if packet[6]==0 && n==128 {continue}
                payload=NinebotFrames.intLE(pieces.count-1+resume+1+(badIndex ? 1 : 0))
            }
            if cmd==10 {continue}
            var ack:[UInt8]=[90,165,UInt8(payload.count),35,62,11,cmd==reject ? 11:0]+payload
            ack += WifiOTA.checksum(ack)
            if corrupt {ack[ack.count-1] ^= 1}
            inbox += ack
        }
    }
    func read(_ n:Int,until:DispatchTime)throws->[UInt8] {
        guard inbox.count>=n else {throw TFTError("missing ACK")}
        defer {inbox.removeFirst(n)}
        return Array(inbox.prefix(n))
    }
}
let image=Data(repeating:3,count:293)
let ok=Mock()
try WifiOTA.run(ok,image){_,_ in}
precondition(ok.commands == [7,8,8,8,9,10] && ok.pieces == [128,128,37])
let resumed=Mock();resumed.resume=1
try WifiOTA.run(resumed,image){_,_ in}
precondition(resumed.pieces == [37])
for kind in 0...5 {
    let bad=Mock()
    if kind<3 {bad.reject=UInt8(7+kind)}
    if kind==3 {bad.corrupt=true}
    if kind==4 {bad.resume=99}
    if kind==5 {bad.badIndex=true}
    do {try WifiOTA.run(bad,image){_,_ in};fatalError("failure expected")}
    catch {precondition(!bad.commands.contains(10));if kind==0 {precondition(bad.commands==[7])}}
}
print("PASS scan, AP, OTA, window, resume, rejection, bad CRC, invalid ACK")
let direct = try AccessPoint(Array("Demo".utf8),Array("12345678".utf8),[192,168,49,1])
precondition(direct.ip=="192.168.49.1")
for (bytes, expected): ([UInt8], String) in [
    ([10,0,0,1], "10.0.0.1"), ([1,0,0,10], "10.0.0.1"),
    ([172,16,1,1], "172.16.1.1"), ([1,1,31,172], "172.31.1.1")
] {
    let point = try AccessPoint(Array("Demo".utf8), Array("12345678".utf8), bytes)
    precondition(point.ip == expected)
}
for bytes: [UInt8] in [[], [10], [172,32,0,1], [8,8,8,8], [192,168,0,255]] {
    precondition((try? AccessPoint(Array("Demo".utf8), Array("12345678".utf8), bytes)) == nil)
}
let testPhone = LocalV4(ip:"192.168.49.33",mask:"255.255.255.0")
precondition(testPhone.matches(direct.ip) && !testPhone.matches(ap.ip))
precondition(!testPhone.matches("bad"))
precondition(LocalV4(ip:"10.3.5.2",mask:"255.255.254.0").matches("10.3.4.1"))
print("PASS IPv4 byte order and netmask")

#if os(macOS)
import Darwin
func loopbackCheck() throws {
    let listener = Darwin.socket(AF_INET,SOCK_STREAM,IPPROTO_TCP)
    precondition(listener >= 0)
    var addr=sockaddr_in()
    addr.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family=sa_family_t(AF_INET)
    addr.sin_addr.s_addr=inet_addr("127.0.0.1")
    var len=socklen_t(addr.sin_len)
    withUnsafeMutablePointer(to:&addr){ p in
        p.withMemoryRebound(to:sockaddr.self,capacity:1) { a in
            precondition(Darwin.bind(listener,a,len)==0)
            precondition(getsockname(listener,a,&len)==0)
        }
    }
    precondition(listen(listener,1)==0)
    let port=UInt16(bigEndian:addr.sin_port)
    let conn=DirectWiFi(testPort:port)
    try conn.open(report:{_ in})
    let peer=accept(listener,nil,nil)
    precondition(peer>=0)
    var polled=pollfd(fd:peer,events:Int16(POLLIN),revents:0)
    precondition(poll(&polled,1,100)==0, "probe sent unexpected data")
    try conn.send(Data([1,2,3]))
    var buffer=[UInt8](repeating:0,count:3)
    precondition(recv(peer,&buffer,3,MSG_WAITALL)==3 && buffer==[1,2,3])
    precondition(Darwin.send(peer,&buffer,3,0)==3)
    let answer=try conn.read(3,until:.now()+1)
    precondition(answer==buffer)
    do {_=try conn.read(1,until:.now()+0.05);fatalError("timeout expected")}catch{}
    conn.close()
    Darwin.close(peer);Darwin.close(listener)
    let refused=DirectWiFi(testPort:port)
    do {try refused.open(report:{_ in});fatalError("expected ECONNREFUSED")} catch {precondition(error.localizedDescription.contains("ECONNREFUSED"))}
    precondition(DirectWiFi.failure("test",50).message.contains("ENETDOWN"))
    precondition(DirectWiFi.failure("test",51).message.contains("ENETUNREACH"))
    print("PASS real loopback TCP: bound address/interface, zero probe payload, data, timeout, refusal, POSIX 50/51")
}
try loopbackCheck()
#endif
if FileManager.default.fileExists(atPath:"Resources/eva_system01.ntm") {
    try checkThemes()
} else {
    print("SKIP theme-fixture checks: vendor theme is not shipped with public source")
}

let requiredAssets=FirmwareLibrary.bundledPackages.map(\.file)+FirmwareCatalog.entries.map(\.file)
if requiredAssets.allSatisfy({FileManager.default.fileExists(atPath:"Resources/"+$0)}) {
    try checkFileInspection(image:URL(fileURLWithPath:"Resources/mios-tft.bin"),theme:URL(fileURLWithPath:"Resources/eva_system01.ntm"))
    try checkBundledPacksAndLocalLibrary()
} else {
    print("SKIP package-fixture checks: third-party/private binaries are not shipped with public source")
}
runVehicleMetricsChecks()
firmwareCatalogChecks()
try disRestoreChecks()
try tftStockRestoreChecks()
precondition(StudioDiagnostics.checks().allSatisfy{$0.1})
print("PASS six offline diagnostics")

var historyTest=VehicleMetricHistory()
let now=Date()
for n in 0...20 {
    let sample=VehicleReading(raw:n,rawHex:"00",value:"\(n)%",timestamp:now)
    historyTest.recordSnapshot([.soc:sample])
}
precondition(historyTest.snapshots.count==20 && historyTest.snapshots.last?.soc?.raw==1)
let backup=VehicleMetric.profile.decode([0x52])!
historyTest.record(backup,for:.profile)
historyTest.clearProfiles()
precondition(historyTest.snapshots.isEmpty && historyTest.firstProfile==0x52)
let custom=Data((0..<256).map{UInt8(truncatingIfNeeded:$0)})
let info=try Inspection.check(custom,name:"sample.bin")
precondition(FirmwareCatalog.allowsCustom(info,board:.dis))
precondition(FirmwareCatalog.allowsCustom(info,board:.tft))
try FirmwareCatalog.verifyCustomRaw(custom,name:info.name,digest:info.id,board:.dis)
precondition((try? FirmwareCatalog.verifyCustomRaw(custom,name:"sample.ntm",digest:info.id,board:.tft))==nil)
precondition((try? FirmwareCatalog.verifyCustomRaw(custom,name:info.name,digest:String(repeating:"0",count:64),board:.dis))==nil)
precondition(!StudioDiagnostics.redact("车: 2PDE0000001234；密码 Abc12345", serial:"2PDE0000001234",password:"Abc12345").contains("Abc12345"))
print("PASS battery snapshots, explicit custom package gates and log redaction")
