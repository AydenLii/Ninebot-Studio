import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct FirmwareHub: View {
    @ObservedObject var car:VehicleHandshakeModel
    @StateObject private var files=PackageScreenState()
#if DEBUG
    @State private var previewRoute:String?
#endif
    var body:some View {
        NavigationStack {
            List {
                Section("彩屏固件") {
                    NavigationLink { WifiPanel(car:car) } label: { Label("先选择固件",systemImage:"externaldrive") }
                    Text("先选文件，再连仪表。查看风险并确认后才会刷写。").font(.footnote).foregroundStyle(.secondary)
                    if let ota=car.ota {
                        ProgressView(value:Double(ota.percent),total:100)
                        Text(ota.stage).font(.callout)
                        if ota.packetCount>0 {Text("包 \(ota.packetIndex) / \(ota.packetCount)").font(.caption.monospacedDigit())}
                        if let outcome=ota.outcome { Text(outcome).font(.footnote) }
                    }
                }
                Section("文件库") {
                    NavigationLink { PackagePanel(car:car) } label: { Label("查看内置包和本地文件",systemImage:"folder") }
                    Text("可以先检查文件，不用连车。下载不会改仪表。").font(.footnote)
                }
            }.navigationTitle("固件")
#if DEBUG
                .onAppear {
                    if previewRoute==nil {
                        let args=ProcessInfo.processInfo.arguments
                        if args.contains("--pack-library") {previewRoute="library"}
                        else if args.contains("--pack-picker") {previewRoute="picker"}
                        else if args.contains("--pack-lab-detail") {previewRoute="lab"}
                    }
                }
                .navigationDestination(isPresented:Binding(get:{previewRoute != nil},set:{if !$0 {previewRoute=nil}})){
                    if previewRoute=="library" { PackagePanel(car:car) }
                    else if previewRoute=="lab",let pack=FirmwareLibrary.bundledPackages.first(where:{$0.category == .lab}) {
                        WifiPanel(car:car,selectedURL:pack.url(),selectedName:pack.file,selectedDigest:pack.digest)
                    } else { WifiPanel(car:car) }
                }
#endif
        }.environmentObject(files).task { await files.loadLocal() }
    }
}

struct PackageIdentityLabel:View {
    let title:String
    let subtitle:String
    let size:Int
    let icon:String
    var body:some View {
        Label {
            VStack(alignment:.leading,spacing:4) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle+" · "+ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } icon:{Image(systemName:icon).foregroundStyle(.teal)}
    }
}

private struct ExportPackage:FileDocument {
    static var readableContentTypes:[UTType] { [.data] }
    var bytes:Data
    init(bytes:Data) { self.bytes=bytes }
    init(configuration:ReadConfiguration) throws { bytes=configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper { FileWrapper(regularFileWithContents:bytes) }
}

@MainActor final class PackageScreenState: ObservableObject {
    @Published private(set) var entries:[InspectionSession.Entry]=[]
    @Published var busy=false
    @Published var message=""
    private var storage:InspectionSession?
    func loadLocal() async {
        guard !busy,storage==nil else{return}
        busy=true
        defer {busy=false}
        do {
            let library=try await Task.detached{try InspectionSession.deviceLibrary()}.value
            storage=library; entries=library.entries
        } catch {message="没能打开本地文件库。"}
    }

    func openBundled(_ package:FirmwareLibrary.BuiltInPackage) async -> [Inspection] {
        guard !busy,let url=package.url() else{return []}
        busy=true
        defer {busy=false}
        do {
            try await Task.detached {
                let info=try Inspection.read(url)
                guard info.id==package.id,info.size==package.size,info.matches else {throw CocoaError(.fileReadCorruptFile)}
            }.value
            return await insert([url])
        } catch {message="内置文件没通过检查。";return []}
    }
    func openReference(_ entry:FirmwareCatalog.Entry) async -> [Inspection] {
        guard !busy else{return []}
        guard let url=entry.bundledURL() else { return await fetch(entry) }
        busy=true
        defer {busy=false}
        do {
            try await Task.detached {
                try FirmwareCatalog.verifyReference(Inspection.load(url),entry:entry)
            }.value
            return await insert([url])
        } catch {message="内置参考文件没通过检查。";return []}
    }
    func add(_ urls:[URL]) async -> [Inspection] {
        guard !busy else { return [] }
        busy=true
        defer{busy=false}
        return await insert(urls)
    }
    private func insert(_ urls:[URL]) async -> [Inspection] {
        var results:[Inspection]=[]
        do {
            if storage == nil { storage=try await Task.detached{try InspectionSession.deviceLibrary()}.value }
            guard let storage else { return [] }
            for url in urls {
                do {
                    let entry=try await Task.detached {try storage.add(url)}.value
                    results.append(entry.info)
                } catch {message=url.lastPathComponent+": "+error.localizedDescription}
            }
            entries=storage.entries
            if results.count==urls.count { message="已检查 \(results.count) 个文件。" }
        } catch { message=error.localizedDescription }
        return results
    }
    func cacheAvailable(_ entry:FirmwareCatalog.Entry) -> Bool {
        FirmwareCatalog.ReferenceCache.local.contains(entry)
    }
    func fetch(_ entry:FirmwareCatalog.Entry,offline:Bool=false) async -> [Inspection] {
        guard !busy else { return [] }
        busy=true;message=offline ? "正在检查手机里的文件…" : "正在下载并检查文件…"
        defer{busy=false}
        do {
            let cache=FirmwareCatalog.ReferenceCache.local
            let bytes:Data
            if offline {
                guard let local=try await Task.detached(operation:{try cache.load(entry)}).value else {
                    message="这部 iPhone 上没有这个文件了，请重新下载。";return []
                }
                bytes=local
            } else {
                bytes=try await FirmwareCatalog.download(entry)
                try await Task.detached {try cache.save(bytes,entry:entry)}.value
            }
            let staging=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:false)
            defer {try? FileManager.default.removeItem(at:staging)}
            let path=staging.appendingPathComponent(entry.file)
            try bytes.write(to:path,options:.atomic)
            return await insert([path])
        } catch {
            message=(offline ? "手机里的文件没通过检查。请重新下载。详情：" : "没能保存文件。请再试一次。详情：")+error.localizedDescription
            return []
        }
    }
    func remove(_ id:String) {
        guard !busy, let storage else { return }
        do { try storage.remove(id);entries=storage.entries }
        catch { message=error.localizedDescription }
    }
}

struct PackagePanel:View {
    @ObservedObject var car:VehicleHandshakeModel
    @EnvironmentObject private var state:PackageScreenState
    @AppStorage("records") private var encoded=Data()
    @State private var picking=false
    @State private var exporting=false
    @State private var export:ExportPackage?
    @State private var name=""
    @State private var pending:InspectionSession.Entry?
    @State private var chosenBoard:FirmwareCatalog.Board?
    @State private var unknownDialog=false
    @State private var confirm=false
    @State private var confirmationSession:UUID?
    private var history:[Inspection] { (try? JSONDecoder().decode([Inspection].self,from:encoded)) ?? [] }
    var body:some View {
        List {
            transferSection
            importSection
            bundledSection("MIOS 原版",categories:[.release,.earlier])
            bundledSection("小哈电量固件",categories:[.lab])
            bundledSection("九号原厂彩屏恢复",categories:[.recovery])
            bundledSection("仪表主题",categories:[.theme])
            savedSection
            referenceSection
            communitySection
            historySection
        }.navigationTitle("固件和主题文件")
        .fileImporter(isPresented:$picking,allowedContentTypes:[.item],allowsMultipleSelection:true) { result in
            if case .success(let urls)=result {Task {addHistory(await state.add(urls))}}
        }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:name) { result in
            if case .failure(let e)=result {state.message="另存失败："+e.localizedDescription}
            export=nil
        }
        .confirmationDialog("你要恢复哪个模块？",isPresented:$unknownDialog,titleVisibility:.visible) {
            Button("DIS"){showUnknown(.dis)}
            Button("TFT"){showUnknown(.tft)}
            Button("取消",role:.cancel){pending=nil}
        } message: { Text("现在只选模块，不会刷写。App 无法确认这个文件适合你的车。") }
        .alert("确认固件恢复",isPresented:$confirm) {
            Button("确认开始",role:.destructive){ restore() }
            Button("取消",role:.cancel){pending=nil;chosenBoard=nil}
        } message: {
            Text("\(chosenBoard?.rawValue ?? "")\(chosenBoard == .tft ? " 蓝牙 · 未实车验证" : "") · 尾号 \(car.identity.map{String($0.serial.suffix(4))} ?? "未知")\n\(pending?.info.name ?? "") · \(pending?.info.size ?? 0) B\n先停车，保持供电，别切出 App。文件不匹配可能导致仪表无法开机；失败后不要立即再刷。")
        }
        .onChange(of:car.sessionID) { _ in pending=nil;chosenBoard=nil;confirm=false }
    }
    private var transferSection: AnyView {
        AnyView(Group {
            if let ota=car.ota {
                Section("传输状态") {
                    ProgressView(value:Double(ota.percent),total:100)
                    Text(ota.stage).font(.callout)
                    if ota.packetCount>0 { Text("包 \(ota.packetIndex) / \(ota.packetCount)").font(.caption.monospacedDigit()) }
                    if let outcome=ota.outcome {Text(outcome).font(.footnote)}
                }
            }
        })
    }

    private var importSection: AnyView {
        AnyView(Group {
            Section("从 iPhone 选文件") {
                Button { picking=true } label: { Label("打开「文件」",systemImage:"folder.badge.plus") }.disabled(state.busy)
                Text("可以选择「我的 iPhone」或「文件」里能打开的任何文件，选中后先检查，不会刷写。")
                    .font(.footnote).foregroundStyle(.secondary)
                if state.busy { ProgressView("正在检查…") }
                if !state.message.isEmpty { Text(state.message).font(.footnote) }
            }
        })
    }

    private var savedSection: AnyView {
        AnyView(Group {
            Section("我保存的文件 · \(state.entries.count)") {
                if state.entries.isEmpty { Text("选过的文件会保存在这里。").foregroundStyle(.secondary) }
                ForEach(state.entries) { pack in
                    DisclosureGroup {
                        overview(pack.info)
                        Button("另存文件") {
                            do {
                                let safe=try Data(contentsOf:pack.url,options:.mappedIfSafe)
                                export=ExportPackage(bytes:safe);name=pack.info.name;exporting=true
                            } catch { state.message="另存失败："+error.localizedDescription }
                        }.disabled(state.busy)
                        if pack.info.isWiFiTFTPackage {
                            Text(pack.info.wifiFlashWarning).font(.footnote).foregroundStyle(.secondary)
                            NavigationLink("在彩屏固件页打开") { WifiPanel(car:car,selectedURL:pack.url,selectedName:pack.info.name,selectedDigest:pack.info.id) }
                        } else if FirmwareCatalog.canSelectRawTarget(pack.info) {
                            if let reference=FirmwareCatalog.entries.first(where:{$0.id==pack.id}) {
                                Text("参考目标："+reference.board.rawValue+"。参考信息不代表兼容。").font(.footnote)
                            } else if let variant=FirmwareLibrary.inspectionOnlyVariant(sha256:pack.id) {
                                Text(variant.label+" · 未确认兼容").font(.footnote)
                            }
                            if let warning=pack.info.wifiWriteRestriction { Text(warning).font(.footnote) }
                            Button("选择文件对应的模块") { pending=pack; chosenBoard=nil; unknownDialog=true }
                                .disabled(!car.isAuthenticated || car.modifyingVehicle)
                            Text("只有知道文件从哪里来、适合哪辆车时才继续。").font(.footnote).foregroundStyle(.orange)

                        }
                        Button("从 App 移除副本",role:.destructive){state.remove(pack.id)}.disabled(state.busy)
                    } label: {
                        PackageIdentityLabel(title:pack.info.title,subtitle:pack.info.categoryName,
                                             size:pack.info.size,icon:pack.info.theme != nil ? "paintpalette":"doc")
                    }
                }
            }
        })
    }

    private var referenceSection: AnyView {
        AnyView(Group {
            Section("原厂恢复参考") {
                ForEach(FirmwareCatalog.entries) { ref in
                    DisclosureGroup(ref.label) {
                        LabeledContent("目标",value:ref.board.rawValue)
                        LabeledContent("大小",value:"\(ref.size) B")
                        Text(ref.sha256).font(.caption2.monospaced()).textSelection(.enabled)
                        Text(ref.validationOnly ? "没有已确认的车型" : ref.prefixes.sorted().joined(separator:" / "))
                            .font(.footnote).foregroundStyle(.secondary)
                        if let url=ref.source { Link("查看文件来源",destination:url) }
                        Button(ref.bundledURL() != nil ? "查看内置文件" : "下载并检查") {
                            Task {addHistory(await state.openReference(ref))}
                        }.disabled(state.busy)
                        if let url=ref.bundledURL() { Button("另存"){ exportReference(ref,url:url) } }

                    }
                }
                Text("和参考文件一致，也不代表适合这台车。不知道怎么恢复时，先别刷。").font(.footnote)
            }
        })
    }

    private var communitySection: AnyView {
        AnyView(Group {
            Section("社区固件识别") {
                DisclosureGroup("查看 \(FirmwareLibrary.inspectionOnlyVariants.count) 种社区固件") {
                    ForEach(FirmwareLibrary.inspectionOnlyVariants) { variant in
                        LabeledContent(variant.label,value:"\(variant.size) B")
                    }
                    Text("这只是识别清单，不提供下载。你可以导入自己持有的文件。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        })
    }

    private var historySection: AnyView {
        AnyView(Group {
            Section("最近检查 · \(history.count)/20") {
                ForEach(history) { info in
                    DisclosureGroup(info.title) {
                        overview(info)
                        Button("删除此记录",role:.destructive){save(history.filter{$0.id != info.id})}
                    }
                }
            }
        })
    }

    private func bundledSection(_ title:String,categories:[FirmwareLibrary.BuiltInPackage.Category])->AnyView {
        AnyView(Section(title) {
            ForEach(FirmwareLibrary.bundledPackages.filter{categories.contains($0.category)}) { item in
                DisclosureGroup {
                    Text(item.writeRestriction ?? "这是旧版 MIOS。先确认车型和仪表，再考虑刷写。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("检查并保存到文件库") {Task {addHistory(await state.openBundled(item))} }.disabled(state.busy)
                    if let url=item.url() {
                        Button("另存"){ exportBuiltIn(item,url:url) }
                        if item.category != .theme {
                            NavigationLink("在彩屏固件页打开"){ WifiPanel(car:car,selectedURL:url,selectedName:item.file,selectedDigest:item.digest) }
                        }
                    }
                } label:{
                    PackageIdentityLabel(title:item.title,subtitle:item.summary,size:item.size,
                                         icon:item.category == .theme ? "paintpalette" : (item.category == .lab ? "testtube.2":"externaldrive"))
                }
            }
        })
    }

    private func exportBuiltIn(_ item:FirmwareLibrary.BuiltInPackage,url:URL) {
        do {
            let bytes=try Inspection.load(url)
            let info=try Inspection.check(bytes,name:item.file)
            guard info.id==item.id,info.size==item.size,info.matches else {throw CocoaError(.fileReadCorruptFile)}
            export=ExportPackage(bytes:bytes);name=item.file;exporting=true
        } catch {state.message="无法另存，内置文件没通过检查。"}
    }
    private func exportReference(_ entry:FirmwareCatalog.Entry,url:URL) {
        do {
            let bytes=try Inspection.load(url)
            try FirmwareCatalog.verifyReference(bytes,entry:entry)
            export=ExportPackage(bytes:bytes);name=entry.file;exporting=true
        } catch {state.message="无法另存，参考文件没通过检查。"}
    }

    @ViewBuilder private func overview(_ info:Inspection)->some View {
        Text(info.categoryName).font(.caption)
        Text(info.id).font(.caption2.monospaced()).textSelection(.enabled)
        Text(info.date,style:.date).font(.caption).foregroundStyle(.secondary)
        if let theme=info.theme {
            LabeledContent("主题",value:theme.title)
            LabeledContent("主题标识",value:theme.slug)
            LabeledContent("CRC32",value:theme.crc32)
        }
        if let entries=info.imageEntries {
            ForEach(Array(entries.enumerated()),id:\.offset) { _,e in LabeledContent(e.name,value:"\(e.expandedSize) B").font(.caption) }
        }
    }
    private func showUnknown(_ board:FirmwareCatalog.Board) {
        guard let pending,FirmwareCatalog.canSelectRawTarget(pending.info) else { self.pending=nil;return }
        chosenBoard=board;confirmationSession=car.sessionID;confirm=true
    }
    private func restore() {
        defer{pending=nil;chosenBoard=nil;confirmationSession=nil}
        guard let pending,let board=chosenBoard,confirmationSession==car.sessionID else {
            state.message="连接已变化，没有开始刷写。";return
        }
        car.restoreFirmware(at:pending.url,info:pending.info,board:board)
    }
    private func save(_ h:[Inspection]) { if let data=try? JSONEncoder().encode(Array(h.prefix(20))) {encoded=data} }
    private func addHistory(_ new:[Inspection]) {
        guard !new.isEmpty else {return}
        var ids=Set<String>()
        save((Array(new.reversed())+history).filter { ids.insert($0.id).inserted })
    }
}

final class FirmwareOperation: @unchecked Sendable {
    private let lock=NSLock()
    private var cancelled=false
    func cancel(){lock.lock();cancelled=true;lock.unlock()}
    func check()throws {
        lock.lock();defer{lock.unlock()}
        if cancelled {throw TFTError("应用已离开前台，停止发送；设备结果未确认")}
    }
}

extension VehicleHandshakeModel {
    func restoreFirmware(at url:URL,info:Inspection,board:FirmwareCatalog.Board) {
        guard let serial=identity?.serial,isAuthenticated,!modifyingVehicle,
              UIApplication.shared.applicationState == .active else { return }
        let current=sessionID, ble=client, token=ble.metricSessionToken
        let op=FirmwareOperation()
        stockOperation=op
        writing=true
        channel?.close();channel=nil
        let previousIdle=UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled=true
        ota = .init(title:info.name,stage:"准备传输",percent:0,packetIndex:0,packetCount:0,running:true,outcome:nil)
        Task { @MainActor in
            defer {
                UIApplication.shared.isIdleTimerDisabled=previousIdle
                stockOperation=nil;writing=false
            }
            do {
                let bytes=try await Task.detached {try Inspection.load(url)}.value
                guard sessionID==current,isAuthenticated,UIApplication.shared.applicationState == .active else { throw TFTError("会话已变化；未开始写入") }
                try op.check()
                let started=Date()
                try await Task.detached {
                    try ble.runFirmwareTransfer(bytes,board:board,selectedName:info.name,selectedDigest:info.id,session:token,operation:op,stage:{ message in
                        DispatchQueue.main.async { [weak self] in
                            guard let self,self.stockOperation===op else {return}
                            self.ota?.stage=message;self.log(message)
                        }
                    },progress:{ index,total in
                        if index%8 != 0 && index != total {return}
                        DispatchQueue.main.async { [weak self] in
                            guard let self,self.stockOperation===op else {return}
                            self.ota?.packetIndex=index;self.ota?.packetCount=total
                            self.ota?.percent=min(99,index*100/max(1,total))
                            if index>8,index<total {
                                let eta=max(1,Int(Date().timeIntervalSince(started)*Double(total-index)/Double(index)))
                                self.ota?.stage="传输中 · 预计剩余 \(eta) 秒"
                            }
                        }
                    })
                }.value
                ota?.percent=100;ota?.running=false
                ota?.stage="已发送重启指令"
                ota?.outcome="传输结束。请重新连接，核对仪表上显示的版本。"
            } catch {
                ota?.running=false;ota?.stage="操作已停止"
                ota?.outcome=StudioDiagnostics.redact(error.localizedDescription,serial:serial)
                log("恢复未确认 · "+error.localizedDescription)
            }
        }
    }
}
