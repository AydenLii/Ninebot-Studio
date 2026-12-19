import SwiftUI
import UniformTypeIdentifiers

extension VehicleHandshakeModel {
    func event(_ s:String) {
        events.append(Date().formatted(date:.omitted,time:.standard)+"  "+StudioDiagnostics.redact(s,serial:identity?.serial,password:point?.password,ssid:point?.ssid)); log(s)
        if events.count>80 {events.removeFirst()}
    }
    func readHotspot(){
        guard let serial=identity?.serial,isAuthenticated,!modifyingVehicle else{return}
        channel?.close();channel=nil;point=nil;hotspotHint="正在打开仪表 Wi-Fi…";linking=true
        event("读取仪表热点 · "+String(serial.prefix(4)))
        let ble=client, session=sessionID, token=client.metricSessionToken
        Task {
            defer {linking=false}
            do {
                let ap=try await Task.detached {try ble.wifiInfo(session: token)}.value
                guard identity?.serial==serial,isAuthenticated,sessionID==session else {throw TFTError("车辆连接已变化")}
                point=ap
                hotspotHint=""
                event("已读取热点 · 仪表 \(ap.ip) · 请在系统设置中连接")
            } catch let timeout as HotspotField.ReplyTimeout {
                guard sessionID == session, isAuthenticated else { return }
                hotspotHint=timeout.localizedDescription+"。请确认仪表已亮屏，再点一次“打开仪表 Wi-Fi”。"
                event("热点读取失败 · "+timeout.localizedDescription+"，已重试一次")
            }catch{
                if sessionID==session {hotspotHint="没能打开仪表 Wi-Fi。确认仪表仍亮着，再试一次。"}
                event("热点读取失败 · "+error.localizedDescription)
            }
        }
    }
    func probe(direct:Bool=true){
        guard let point,let serial=identity?.serial,isAuthenticated,!modifyingVehicle else{return}
        channel?.close();channel=nil
        let rows=LocalV4.current()
        event("0.4.0 · 目标 "+point.ip+":16868")
        for row in rows {event("手机 Wi-Fi "+row.ip+" · 掩码 "+row.mask)}
        guard !rows.isEmpty else {event("未取得 Wi-Fi IPv4，请核对热点和自动分配地址");return}
        guard !rows.contains(where:{$0.ip==point.ip}) else {event("仪表地址与手机相同，停止测试");return}
        guard let local=rows.first(where:{$0.matches(point.ip)}) else {event("仪表与手机不在同一网段。请核对热点及路由器地址，未发送请求");return}
        linking=true;progress=0
        event("连接 Wi-Fi TCP 16868，未发送升级命令")
        let socket:any TFTConnection
        if direct {
            event("通过已连接的仪表 Wi-Fi 建立连接")
            socket=DirectWiFi(point,local:local)
        } else {
            event("通过系统网络接口建立连接")
            socket=WifiChannel(point)
        }
        let session=sessionID
        Task {
            defer {linking=false}
            do {
                let report:@Sendable (String)->Void = { [weak self] line in
                    DispatchQueue.main.async { [weak self] in self?.event(line) }
                }
                try await Task.detached {try socket.open(report:report)}.value
                guard identity?.serial==serial,isAuthenticated,sessionID==session,UIApplication.shared.applicationState == .active else {throw TFTError("车辆或前台状态变化")}
                guard LocalV4.current().contains(where:{$0.ip==local.ip && $0.mask==local.mask}) else {throw TFTError("Wi-Fi 地址变化，请重新连接")}
                channel=socket
                event("TCP 已连通，尚未验证对端身份和固件兼容性")
            } catch {socket.close();event("连接失败 · "+error.localizedDescription)}
        }
    }
    func writeImage(_ image:Data, info:Inspection, serial:String){
        guard let socket=channel,!modifyingVehicle,identity?.serial==serial,isAuthenticated,
              UIApplication.shared.applicationState == .active,info.isWiFiTFTPackage,
              (try? Inspection.check(image,name:"").id)==info.id else {event("条件变化，未写入");return}
        writing=true;channel=nil;progress=0;wifiWriteSummary="正在准备发送固件…"
        event("TFT · "+String(info.id.prefix(12))+" · "+String(image.count)+" B")
        let previous=UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled=true
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {
                try WifiOTA.run(socket,image){stage,pct in
                    DispatchQueue.main.async {
                        self.progress=pct
                        if pct==100 { self.wifiWriteSummary="固件已发送，已请仪表重启。请在仪表上核对版本；App 暂时无法确认安装结果。" }
                        else if pct==99 && stage.hasPrefix("VERIFY") { self.wifiWriteSummary="文件已发完，正在等仪表检查。" }
                        else if pct>0 { self.wifiWriteSummary="正在发送固件。请保持仪表供电，别切出 App。" }
                        if !stage.hasPrefix("已确认") {self.event(stage)}
                    }
                }
            }
            socket.close()
            DispatchQueue.main.async {
                UIApplication.shared.isIdleTimerDisabled=previous
                self.writing=false
                self.point=nil
                if case .failure(let e)=result {
                    self.wifiWriteSummary="没有确认传输完成。先查看仪表状态，不要马上再刷。"
                    self.event("传输未确认 · "+e.localizedDescription)
                }
            }
        }
    }
}

struct WifiPanel: View {
    @ObservedObject var car: VehicleHandshakeModel
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var files:PackageScreenState
    @StateObject private var access=LocalAccess()
    @StateObject private var ui=WifiFields()
    var selectedURL: URL? = nil
    var selectedName: String? = nil
    var selectedDigest: String? = nil
    var body: some View {
            List {
                Section("1. 选择彩屏固件") {
                    if let meta=ui.meta {
                        PackageIdentityLabel(title:meta.title,subtitle:meta.categoryName,size:meta.size,icon:"externaldrive")
                    }
                    Button {ui.choose=true} label: {
                        Label(ui.meta==nil ? "选择文件" : "换一个文件",systemImage:"folder")
                    }
                    if !ui.fileHint.isEmpty {Text(ui.fileHint).font(.footnote).foregroundStyle(.secondary)}
                    if let meta=ui.meta {
                        if meta.isWiFiTFTPackage {
                            Label(meta.wifiFlashWarning,systemImage:"exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        } else {
                            Text("已打开，但这个文件不是 App 能识别的彩屏固件。").font(.footnote)
                        }
                        DisclosureGroup("文件指纹") {
                            Text(meta.id).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }.disabled(car.linking || car.writing || ui.busy)
                if ui.canWrite {
                Section("连接权限") {
                    Button(access.running ? "停止检测" : "检查本地网络权限"){
                        if access.running {access.finish()} else {access.start {car.event($0)}}
                    }
                    Text(access.message).font(.footnote)
                    Button("打开 App 设置，检查本地网络权限"){if let url=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(url)}}
                }.disabled(car.writing || car.linking)
                Section("2. 连接仪表 Wi-Fi") {
                    Text(car.deviceLabel).bold()
                    Button("打开仪表 Wi-Fi"){ui.show=false;car.readHotspot()}.disabled(!car.isAuthenticated)
                    if let ap=car.point {
                        LabeledContent("Wi-Fi",value:ap.ssid)
                        Button(ui.show ? "隐藏密码" : "查看临时密码"){ui.show.toggle()}
                        if ui.show && phase == .active { Text(ap.password).monospaced().privacySensitive() }
                        Text("请在系统设置中加入上方 Wi-Fi，保留无互联网连接，然后返回。").font(.footnote)
                        LabeledContent("仪表地址",value:ap.ip+":16868")
                        Button("连接仪表"){ui.connectionHint="正在尝试连接仪表…";car.probe(); if !car.linking && car.channel == nil {ui.connectionHint="没连上仪表。检查 iPhone 是否连对 Wi-Fi。"}}.buttonStyle(.borderedProminent)
                        Text("这一步只检查能否连上仪表，不会改固件。").font(.footnote)
                        
                        if car.channel != nil {Label("已连上仪表",systemImage:"checkmark.circle")}
                        else if !ui.connectionHint.isEmpty {Text(ui.connectionHint).font(.footnote)}

                    } else if car.isAuthenticated {
                        Text(car.hotspotHint.isEmpty ? "点上方按钮打开仪表 Wi-Fi。" : car.hotspotHint).font(.footnote)
                    } else {Text("请先从首页连车，再打开仪表 Wi-Fi。").font(.footnote)}
                }.disabled(car.linking || car.writing || access.running)
                Section("3. 核对后再刷写") {
                    Text("仅支持 TFT。无法确认硬件匹配或原厂恢复路径时请勿写入。连接测试不会刷写。").foregroundStyle(.orange)
                    Button("刷写彩屏固件",role:.destructive){
                        ui.serial=car.identity?.serial ?? "";ui.session=car.sessionID;ui.confirmedDigest=ui.meta?.id;ui.confirm=true
                    }.disabled(access.running || car.channel==nil || !car.isAuthenticated || !ui.canWrite || car.writing || ui.busy || car.linking)
                    if car.writing { ProgressView(value:Double(car.progress),total:100) }
                    if !car.wifiWriteSummary.isEmpty { Text(car.wifiWriteSummary).font(.footnote) }
                    if !car.writing {
                        if ui.meta == nil {Text("先在上面选择固件文件。").font(.footnote)}
                        else if !ui.canWrite {Text("这个文件只能查看，不能从这里刷写。").font(.footnote)}
                        else if car.channel == nil {Text("先连上仪表，再回来确认刷写。").font(.footnote)}
                    }
                }
                } else if ui.meta == nil && !ui.busy {
                    Text("可以先选择文件查看用途和版本。").font(.footnote).foregroundStyle(.secondary)
                }
                DisclosureGroup("查看连接和刷写记录") {
                    if car.linking || ui.busy {ProgressView()}
                    ShareLink(item:car.events.joined(separator:"\n")) {Label("分享诊断记录",systemImage:"square.and.arrow.up")}
                    ForEach(Array(car.events.reversed().enumerated()),id:\.offset){_,s in Text(s).font(.caption.monospaced())}
                }
            }.navigationTitle("彩屏固件")
            .confirmationDialog("刷写彩屏固件？",isPresented:$ui.confirm,titleVisibility:.visible){
                Button("我已核对，开始刷写",role:.destructive) {
                    if ui.canWrite,let meta=ui.meta,ui.session==car.sessionID,ui.confirmedDigest==meta.id {
                        car.writeImage(ui.image,info:meta,serial:ui.serial)
                    }
                }
                Button("取消",role:.cancel) {}
            } message: {
                Text("\(ui.meta?.title ?? "") · 仪表尾号 \(ui.serial.suffix(4))\n\(ui.meta?.wifiFlashWarning ?? "")\n请停车、保持供电，不要退出 App。误刷可能导致仪表无法启动。")
            }
            .sheet(isPresented:$ui.choose) { fileChoices }
            .onAppear {
                if let selectedURL,ui.meta==nil && !ui.busy { load(selectedURL,name:selectedName,expectedDigest:selectedDigest) }
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--pack-picker") {ui.choose=true}
#endif
            }
            .onChange(of:car.linking) { waiting in
                if !waiting && !ui.connectionHint.isEmpty && car.channel == nil {
                    ui.connectionHint="没连上仪表。确认已加入仪表 Wi-Fi，再试一次。"
                }
            }
            .onDisappear {access.finish()}
            .onChange(of:phase){p in
                if p != .active {ui.show=false}
                if p == .background {access.finish()}
                if p == .background && !car.writing {car.channel?.close();car.channel=nil;ui.confirm=false}
            }
    }
    private var fileChoices:some View {
        NavigationStack {
            List {
                Section("本地文件") {
                    Button {ui.picking=true} label: {Label("从「文件」选择",systemImage:"folder")}
                    Text("可以先打开查看。选择文件不会刷写。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(files.entries){entry in
                        Button {
                            ui.choose=false
                            load(entry.url,name:entry.info.name,expectedDigest:entry.info.id)
                        } label:{
                            PackageIdentityLabel(title:entry.info.title,subtitle:entry.info.categoryName,size:entry.info.size,icon:"doc")
                        }
                    }
                }
                packageChoices("发布版和旧版",categories:[.release,.earlier])
                packageChoices("仿真包（未验证实车）",categories:[.lab])
            }.navigationTitle("选择文件")
                .toolbar { ToolbarItem(placement:.cancellationAction){Button("关闭"){ui.choose=false}} }
                .fileImporter(isPresented:$ui.picking,allowedContentTypes:[.item]){result in
                    switch result {
                    case .success(let url): ui.choose=false;load(url)
                    case .failure(let error):
                        if (error as NSError).code != NSUserCancelledError {
                            ui.choose=false;ui.fileHint="没能打开文件，请再选一次。"
                        }
                    }
                }.task{await files.loadLocal()}
        }
    }

    private func packageChoices(_ name:String,categories:[FirmwareLibrary.BuiltInPackage.Category])->some View {
        Section(name) {
            ForEach(FirmwareLibrary.bundledPackages.filter{categories.contains($0.category)}){item in
                Button {ui.choose=false;load(item.url(),name:item.file,expectedDigest:item.id)} label:{
                    PackageIdentityLabel(title:item.title,subtitle:item.summary,size:item.size,
                                         icon:item.category == .lab ? "testtube.2":"externaldrive")
                }.buttonStyle(.plain)
            }
        }
    }

    func load(_ url:URL?,name:String?=nil,expectedDigest:String?=nil){
        guard !ui.busy,!car.writing else {return}
        ui.confirm=false;ui.session=nil;ui.confirmedDigest=nil;ui.serial=""
        ui.meta=nil;ui.image=Data();ui.fileHint="正在检查文件…";ui.busy=true
        Task {
            defer{ui.busy=false}
            do {
                guard let url else {throw CocoaError(.fileNoSuchFile)}
                let (data,info)=try await Task.detached {
                    let d=try Inspection.load(url)
                    let meta=try Inspection.check(d,name:name ?? url.lastPathComponent)
                    guard expectedDigest==nil || meta.id==expectedDigest else {throw CocoaError(.fileReadCorruptFile)}
                    return (d,meta)
                }.value
                ui.meta=info
                if info.isWiFiTFTPackage {ui.image=data}
                ui.fileHint=""
                car.event("已打开文件 · "+String(info.id.prefix(12)))
            } catch {ui.fileHint="没能读到完整文件，或文件内容变了。请重新选择。";car.event(error.localizedDescription)}
        }
    }

}

final class WifiFields: ObservableObject {
    @Published var connectionHint=""
    @Published var fileHint=""
    @Published var image=Data()
    @Published var meta:Inspection?
    @Published var picking=false
    @Published var choose=false
    var canWrite:Bool {meta?.isWiFiTFTPackage == true && !image.isEmpty}
    var confirmedDigest:String?
    @Published var show=false
    @Published var confirm=false
    @Published var serial=""
    var session:UUID?
    @Published var busy=false
}
