import SwiftUI
import UniformTypeIdentifiers

struct LocalTheme:Identifiable {
    let id:String
    let package:ThemePackage
    // nil means bundled; bundled assets never enter the removal path.
    let cachedURL:URL?
}

@MainActor final class ThemeLibrary:ObservableObject {
    @Published var packages=[LocalTheme]()
    @Published var picking=false
    @Published var show=false
    @Published var removing:ThemeSlot?
    @Published var removingLocal:LocalTheme?
    @Published var note=""
    @Published var loading=false
    private let dir=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Themes")
    func reload(importing url:URL?=nil, removing item:LocalTheme?=nil){
        guard !loading else {return}
        loading=true
        let folder=dir
        Task {
            defer {loading=false}
            do {
                let (items,warnings)=try await Task.detached {()->([LocalTheme],[String]) in
                    let fm=FileManager.default
                    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
                    var list=[LocalTheme](),warnings=[String]()
                    if let item {
                        let expected=folder.appendingPathComponent(item.id+".ntm").standardizedFileURL
                        guard let cached=item.cachedURL,cached.standardizedFileURL==expected else {
                            throw TFTError("内置主题不能移除")
                        }
                        try fm.removeItem(at:expected)
                    }
                    if let url {
                        guard url.pathExtension.lowercased()=="ntm" else {throw TFTError("请选择 .ntm 文件")}
                        let pack=try ThemePackage(Inspection.load(url))
                        let result=try Inspection.check(pack.bytes,name:"")
                        if !result.matches {
                            try pack.bytes.write(to:folder.appendingPathComponent(result.id+".ntm"),options:.atomic)
                        }
                    }
                    if let eva=Bundle.main.url(forResource:"eva_system01",withExtension:"ntm") {
                        let d=try Inspection.load(eva)
                        let result=try Inspection.check(d,name:"")
                        guard result.matches else {throw TFTError("内置 EVA 主题没通过文件检查")}
                        list.append(LocalTheme(id:result.id,package:try ThemePackage(d),cachedURL:nil))
                    } else {warnings.append("这版 App 没有附带 EVA 主题")}
                    for file in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).sorted(by:{$0.path<$1.path}) where file.pathExtension=="ntm" {
                        do {
                            let p=try ThemePackage(Inspection.load(file))
                            let hash=try Inspection.check(p.bytes,name:"").id
                            guard file.lastPathComponent==hash+".ntm" else {throw TFTError("缓存摘要不符")}
                            if !list.contains(where:{$0.id==hash}) {
                                list.append(LocalTheme(id:hash,package:p,cachedURL:file))
                            }
                        }catch{warnings.append("已跳过损坏的主题")}
                    }
                    return (list,warnings)
                }.value
                packages=items
                note=warnings.isEmpty ? (item != nil ? "已从本机移除，未更改仪表" : (url==nil ? "":"主题已添加到这部 iPhone")):warnings.joined(separator:" · ")
            }catch{note=error.localizedDescription}
        }
    }
}

extension VehicleHandshakeModel {
    func theme(_ action:ThemeAction) {
        guard !modifyingVehicle,isAuthenticated,let serial=identity?.serial,let ap=point,
              UIApplication.shared.applicationState == .active else {return}
        guard let local=LocalV4.current().first(where:{$0.ip != ap.ip && $0.matches(ap.ip)}) else {
            catalog=nil;themeStatus="还没连上仪表 Wi-Fi。请到 iPhone 设置里连接，再回来。";return
        }
        let expected=catalog,session=sessionID
        let message:String
        switch action {
        case .read:message="读取仪表上的主题"
        case .upload(let pack,_):message="上传 "+pack.title
        case .select:message="切换主题"
        case .remove:message="删除主题"
        }
        channel?.close();channel=nil
        linking=true;themePercent=0;themeStatus=message+"…"
        event("主题操作 · "+message)
        let old=UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled=true
        let worker=Task.detached(priority:.userInitiated) { [weak self] in
            let client=ThemeClient(try ThemeUDP(ip:ap.ip,local:local))
            return try client.run(action,expected:expected){pct in
                DispatchQueue.main.async { [weak self] in self?.themePercent=pct }
            }
        }
        themeTask=worker
        Task {
            defer {linking=false;themeTask=nil;UIApplication.shared.isIdleTimerDisabled=old}
            do {
                let fresh=try await worker.value
                guard !worker.isCancelled,isAuthenticated,sessionID==session,identity?.serial==serial,point?.ssid==ap.ssid,
                      LocalV4.current().contains(where:{$0.ip==local.ip && $0.mask==local.mask})
                else {throw CancellationError()}
                catalog=fresh
                switch action {
                case .read: themeStatus=""
                case .upload(_,let activate): themeStatus=activate ? "主题已上传并启用" : "主题已上传，当前主题没换"
                case .select: themeStatus="已换好主题"
                case .remove: themeStatus="已从仪表删除"
                }
            }catch {
                catalog=nil
                event("主题操作详情："+error.localizedDescription)
                if error is CancellationError { themeStatus="连接中断了。先刷新，看看仪表现在用的是哪个主题。" }
                else if case .read=action { themeStatus="没读到仪表上的主题。检查仪表是否亮着、Wi-Fi 是否连对，再试一次。" }
                else { themeStatus="没确认这次操作是否完成。先刷新，不要重复上传或删除。" }
            }
            event(themeStatus)
        }
    }
}

struct ThemePanel:View {
    @ObservedObject var car:VehicleHandshakeModel
    var isSelected:Bool
    var connectVehicle:()->Void
    @StateObject private var library=ThemeLibrary()
    @Environment(\.scenePhase) private var phase
    @State private var refreshOnReturn=false
    @State private var wantsDirectory=false
    @State private var chosenID:String?
    @State private var confirmUpload:LocalTheme?
    @State private var resumeCheck:Task<Void,Never>?

    private var chosen:LocalTheme? { library.packages.first{$0.id==chosenID} }
    private var currentName:String {
        guard let catalog=car.catalog else { return "尚未读取" }
        return catalog.active == 255 ? "仪表自带主题" :
            (catalog.slots.first{$0.id==catalog.active}?.title ?? "未能确认")
    }

    var body:some View {
        NavigationStack {
            List {
                Section("当前主题") {
                    Label(currentName,systemImage:car.catalog == nil ? "paintpalette" : "checkmark.circle.fill")
                        .font(.headline)
                    if car.catalog == nil {
                        Text("可以先选主题，连上仪表再换。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("选一个主题") {
                    ForEach(library.packages){item in
                        Button { chosenID=item.id } label: {
                            HStack {
                                Image(systemName:"paintpalette")
                                VStack(alignment:.leading,spacing:5) {
                                    Text(item.package.title).foregroundStyle(.primary)
                                    Text(summary(item)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if chosenID==item.id { Image(systemName:"checkmark.circle.fill").foregroundStyle(.teal) }
                            }
                        }.buttonStyle(.plain)
                    }
                    Button {library.picking=true} label:{Label("从文件添加主题",systemImage:"plus")}
                    if library.loading { ProgressView("正在检查文件…") }
                    if !library.note.isEmpty { Text(library.note).font(.footnote).foregroundStyle(.secondary) }
                }.disabled(library.loading || car.modifyingVehicle)
                Section(chosen.map{"已选："+$0.package.title} ?? "连接仪表") {
                    nextStep
                    if car.themeTask != nil {
                        if car.themePercent>0 {ProgressView("上传中 \(car.themePercent)%",value:Double(car.themePercent),total:100)}
                        else {ProgressView("正在和仪表通信…")}
                    }
                    if !car.themeStatus.isEmpty { Text(car.themeStatus).font(.footnote).foregroundStyle(.secondary) }
                    if let item=chosen,item.cachedURL != nil {
                        Button("从 iPhone 移除所选主题",role:.destructive){library.removingLocal=item}
                            .disabled(car.modifyingVehicle || library.loading)
                    }
                }
                if let catalog=car.catalog {
                    Section("仪表上的主题（\(catalog.slots.count)/8）") {
                        row("仪表自带主题",255,catalog)
                        ForEach(catalog.slots){slot in
                            VStack(alignment:.leading,spacing:6) {
                                row(slot.title,slot.id,catalog)
                                if catalog.active != slot.id {
                                    Button("从仪表删除",role:.destructive){library.removing=slot}
                                        .buttonStyle(.borderless).font(.caption)
                                }
                            }
                        }
                        Button("刷新主题列表") { openDirectory() }
                        Text("要删除正在用的主题，请先换到另一个。").font(.footnote).foregroundStyle(.secondary)
                    }.disabled(car.modifyingVehicle)
                }
            }.navigationTitle("换主题")
            .confirmationDialog("从仪表删除「\(library.removing?.title ?? "")」？",isPresented:Binding(get:{library.removing != nil},set:{if !$0 {library.removing=nil}}),titleVisibility:.visible,presenting:library.removing){slot in
                Button("从仪表删除",role:.destructive){
                    if let cat=car.catalog,cat.active != slot.id,cat.slots.contains(slot) {car.theme(.remove(slot.id))}
                }
            } message:{_ in Text("iPhone 上的主题文件会保留。")}
            .alert("从 iPhone 移除主题？",isPresented:Binding(get:{library.removingLocal != nil},set:{if !$0 {library.removingLocal=nil}}),presenting:library.removingLocal){item in
                Button("移除文件",role:.destructive){library.reload(removing:item); if chosenID==item.id {chosenID=nil}}
                Button("取消",role:.cancel){}
            } message:{_ in Text("不会删除仪表上已经安装的主题。")}
            .confirmationDialog("把「\(confirmUpload?.package.title ?? "")」上传到仪表？",
                                isPresented:Binding(get:{confirmUpload != nil},set:{if !$0 {confirmUpload=nil}}),
                                titleVisibility:.visible,presenting:confirmUpload){item in
                Button("上传并使用") { upload(item,activate:true) }
                Button("只上传，不换主题") { upload(item,activate:false) }
                Button("取消",role:.cancel){}
            } message:{_ in Text("停车后操作，上传时保持仪表亮着。")}
            .fileImporter(isPresented:$library.picking,allowedContentTypes:[.data]){r in
                if case .success(let url)=r {library.reload(importing:url)}
                else if case .failure(let error)=r, (error as NSError).code != NSUserCancelledError {
                    library.note="没能打开这个文件，请重新选择主题文件。"
                }
            }
            .onAppear {if library.packages.isEmpty {library.reload()}}
            .onChange(of:phase){value in
                if value == .background {
                    resumeCheck?.cancel()
                    library.show=false;library.removing=nil;library.removingLocal=nil;confirmUpload=nil
                    refreshOnReturn=isSelected && (wantsDirectory || car.catalog != nil || car.themeTask != nil)
                }
                if value == .active {
                    resumeReading()
                    if refreshOnReturn {
                        resumeCheck?.cancel()
                        resumeCheck=Task { @MainActor in
                            try? await Task.sleep(nanoseconds:700_000_000)
                            if !Task.isCancelled { resumeReading() }
                        }
                    }
                }
            }
            .onChange(of:isSelected){selected in if selected {resumeReading()} else {resumeCheck?.cancel()} }
            .onChange(of:car.linking){if !$0 {resumeReading()}}
            .onChange(of:car.writing){if !$0 {resumeReading()}}
            .onChange(of:car.sessionID){_ in wantsDirectory=false; refreshOnReturn=false; library.show=false; confirmUpload=nil}
        }
    }

    @ViewBuilder private var nextStep:some View {
        if !car.isAuthenticated {
            Button("先连车",action:connectVehicle)
        } else if car.point == nil {
            Button("打开仪表 Wi-Fi"){ wantsDirectory=true; library.show=false; car.readHotspot() }
                .buttonStyle(.borderedProminent).disabled(car.modifyingVehicle)
            if !car.hotspotHint.isEmpty { Text(car.hotspotHint).font(.footnote).foregroundStyle(.secondary) }
        } else if let ap=car.point,car.catalog == nil {
            LabeledContent("Wi-Fi 名称",value:ap.ssid)
            Button(library.show ? "隐藏 Wi-Fi 密码":"查看 Wi-Fi 密码"){library.show.toggle()}
            if library.show && phase == .active { Text(ap.password).monospaced().privacySensitive() }
            Text("到 iPhone 设置 → Wi-Fi，连上这个网络。提示没有互联网时保持连接，再回到这里。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("我已连上，读取主题"){openDirectory()}.buttonStyle(.borderedProminent).disabled(car.modifyingVehicle)
            Button("重新打开仪表 Wi-Fi"){wantsDirectory=true;library.show=false;car.readHotspot()}.disabled(car.modifyingVehicle)
        } else if let item=chosen, let catalog=car.catalog {
            if let slot=catalog.slots.first(where:{$0.matches(item.package)}) {
                if slot.id==catalog.active {Label("正在使用",systemImage:"checkmark.circle").foregroundStyle(.teal)}
                else { Button("使用这个主题") { car.theme(.select(slot.id)) }.buttonStyle(.borderedProminent).disabled(car.modifyingVehicle) }
            } else if catalog.slots.count>=8 {
                Text("仪表放满了。先在下方删掉一个不用的主题。").font(.footnote)
            } else {
                Button("上传到仪表"){confirmUpload=item}.buttonStyle(.borderedProminent).disabled(car.modifyingVehicle)
            }
        } else {
            Text("从上方选一个手机里的主题，或切换下方已经装好的主题。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func summary(_ item:LocalTheme)->String {
        guard let catalog=car.catalog else {return "已存到这部 iPhone"}
        if let slot=catalog.slots.first(where:{$0.matches(item.package)}) {
            return slot.id==catalog.active ? "正在使用":"已装到仪表"
        }
        return "还没装到仪表"
    }

    private func upload(_ item:LocalTheme,activate:Bool) {
        guard isSelected,phase == .active,!car.modifyingVehicle,let cat=car.catalog,cat.slots.count<8,
              !cat.slots.contains(where:{$0.matches(item.package)}) else {return}
        car.theme(.upload(item.package,activate))
    }

    private func openDirectory() {
        wantsDirectory=true
        car.theme(.read)
    }

    private func resumeReading() {
        guard refreshOnReturn,isSelected,phase == .active,!car.modifyingVehicle,car.isAuthenticated,let ap=car.point else{return}
        // Test that the phone has joined a matching local network. The directory request is read-only.
        guard LocalV4.current().contains(where:{$0.ip != ap.ip && $0.matches(ap.ip)}) else {return}
        refreshOnReturn=false
        openDirectory()
    }

    private func row(_ name:String,_ id:Int,_ catalog:ThemeCatalog)->some View {
        HStack {
            Text(name)
            Spacer()
            if id==catalog.active {Label("正在使用",systemImage:"checkmark.circle.fill").foregroundStyle(.teal)}
            else {Button("使用"){car.theme(.select(id))}.buttonStyle(.bordered)}
        }
    }
}
