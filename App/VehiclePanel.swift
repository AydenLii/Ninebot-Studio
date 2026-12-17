import SwiftUI
import CoreBluetooth
import CryptoKit
import UIKit

@MainActor final class MetricsScreenModel: ObservableObject {
    @Published private(set) var history = VehicleMetricHistory()
    @Published private(set) var issues: [VehicleMetric:String] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var currentSessionFields: Set<VehicleMetric> = []
    @Published var notice = ""
    private var serial: String?
    private var key: String?
    private var work: Task<Void,Never>?
    private var activeID: UUID?
    init() {}
    func attach(_ next: String?) {
        guard next != serial else { return }
        cancel()
        serial = next
        key = next.map { "ninebot.metrics.v1."+SHA256.hash(data:Data(("studio-data:"+$0).utf8)).map { String(format:"%02x",$0) }.joined() }
        history = key.flatMap { UserDefaults.standard.data(forKey:$0) }.flatMap { try? JSONDecoder().decode(VehicleMetricHistory.self,from:$0) } ?? VehicleMetricHistory()
        issues = [:]; notice = ""; currentSessionFields = []
    }
    private func persist() -> Bool {
        guard let key, let data = try? JSONEncoder().encode(history) else { return false }
        UserDefaults.standard.set(data,forKey:key)
        return UserDefaults.standard.data(forKey:key) == data
    }
    func clearHistory() {
        guard !refreshing else { return }
        history.clearProfiles()
        if !persist() { notice="本机历史删除未保存。" }
    }
    func cancel() { work?.cancel() }
    func connectionChanged(_ serial: String?) {
        cancel()
        currentSessionFields = []
        attach(serial)
    }
    func available(_ car:VehicleHandshakeModel) -> Bool {
        car.isAuthenticated && !car.modifyingVehicle && !refreshing && car.identity != nil && UIApplication.shared.applicationState == .active
    }
    func refresh(_ car: VehicleHandshakeModel,fields:[VehicleMetric] = VehicleMetric.allCases) {
        guard available(car), let serial=car.identity?.serial else { return }
        attach(serial)
        let session = car.sessionID, token = car.client.metricSessionToken, id = UUID()
        activeID=id
        refreshing=true; car.linking=true
        work=Task { @MainActor [weak self] in
            defer {
                if let self, self.activeID == id {
                    self.refreshing=false; self.work=nil; self.activeID=nil; car.linking=false
                }
            }
            var sampled:[VehicleMetric:VehicleReading]=[:]
            for field in fields {
                guard let self, !Task.isCancelled, car.sessionID == session, car.isAuthenticated,
                      UIApplication.shared.applicationState == .active else { return }
                self.issues[field]=nil
                self.currentSessionFields.remove(field)
                let result: Result<VehicleReading,Error> = await withCheckedContinuation { c in
                    car.client.readMetric(field,session:token) { c.resume(returning:$0) }
                }
                guard !Task.isCancelled, car.sessionID == session else { return }
                switch result {
                case .success(let value):
                    self.history.record(value,for:field)
                    if value.value != nil { self.currentSessionFields.insert(field) }
                    if [.soc,.profile,.capacity].contains(field) { sampled[field]=value }
                    if !self.persist() { self.notice="无法保存本机读数。" }
                case .failure: self.issues[field]="没读到新数据，下方如有数值是上次记录"
                }
            }
            if let self, car.sessionID==session, !sampled.isEmpty {
                self.history.recordSnapshot(sampled)
                _=self.persist()
            }
        }
    }
    var profile: BatteryProfile? {
        history.last[.profile].flatMap{ UInt8(exactly:$0.raw) }.flatMap(BatteryProfile.init)
    }
    func calibrate(_ car:VehicleHandshakeModel,target:BatteryProfile) {
        guard available(car),let serial = car.identity?.serial, serial==self.serial,
              let current=profile, let backup=history.firstProfile,
              current != target, BatteryProfile(raw:backup) != nil, persist() else {
            notice="有效档位或首次档位备份未通过检查。未发送。";return
        }
        let session=car.sessionID, lifetime=FirmwareOperation()
        car.stockOperation=lifetime;car.writing=true
        car.client.calibrateBattery(from:current,to:target,session:car.client.metricSessionToken,operation:lifetime) { result in
            Task { @MainActor in
                car.stockOperation=nil;car.writing=false
                guard car.sessionID==session else { return }
                switch result {
                case .success(let reading):
                    self.history.record(reading,for:.profile); _=self.persist()
                    self.notice="已读取新档位："+target.label
                case .failure(let e): self.notice="未确认修改："+e.localizedDescription+"；请先重新读取，不要重复发送。"
                }
            }
        }
    }
}

struct ReadingRow: View {
    let metric:VehicleMetric
    let reading:VehicleReading?
    let issue:String?
    var isFromThisConnection = false
    private var name:String {
        switch metric {
        case .soc:return "原车计量器电量"
        case .disVoltage:return "仪表设定电压"
        case .disVersion:return "仪表模块版本编号"
        case .capacity:return "计量器记录的容量"
        case .profile:return "已设置的容量档位"
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            LabeledContent(name,
                           value: reading?.value ?? (reading == nil ? "还没读到" : "无法读取"))
            if let reading, reading.value != nil {
                Text((isFromThisConnection ? "读取于 " : "上次记录 · ") +
                     reading.timestamp.formatted(date:.abbreviated,time:.shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
        }
    }
}

struct VehicleConnectionSections: View {
    @ObservedObject var car:VehicleHandshakeModel
    var advanced=false
    @State private var confirmPair=false

    var body:some View {
        Section("车辆连接") {
            Label(car.deviceLabel,systemImage:car.isAuthenticated ? "checkmark.circle.fill":"scooter")
                .font(.headline).foregroundStyle(car.isAuthenticated ? Color.teal : Color.primary)
            if car.statusText != "还没连车" {
                Text(car.statusText).font(.subheadline).foregroundStyle(.secondary)
            }
            if car.isAuthenticated {
                Button("断开连接") { car.disconnect() }.disabled(car.modifyingVehicle)
            } else if car.isPairing || car.isConnecting {
                ProgressView(car.isPairing ? "正在核对车辆…" : "正在连车…")
                if car.isConnecting { Button("取消连接") { car.disconnect() } }
            } else if car.identity != nil {
                Button("配对这辆车") { confirmPair=true }.buttonStyle(.borderedProminent)
                if advanced { Button("用上次的配对信息再试一次") { car.attemptStoredLogin() } }
                Button("断开连接") { car.disconnect() }.disabled(car.modifyingVehicle)
            } else if car.phase == .scanning {
                ProgressView("正在找附近的车…")
                Button("停止查找") { car.stopScan() }
            } else if car.bluetoothState == .poweredOn {
                if car.canReconnect {
                    Button("连接上次车辆") { car.reconnect() }
                        .buttonStyle(.borderedProminent).disabled(car.modifyingVehicle)
                }
                Button(car.canReconnect ? "查找其他车辆" : "查找附近车辆") { car.scan(unfiltered:false) }
                    .disabled(car.modifyingVehicle)
                if advanced {
                    DisclosureGroup("找不到车辆？") {
                        Button("查看附近所有蓝牙设备") { car.scan(unfiltered:true) }
                            .disabled(car.modifyingVehicle)
                    }
                }
            } else if car.bluetoothState == .unauthorized {
                Button("打开设置，允许蓝牙") { openSettings() }
            } else if car.bluetoothState == .poweredOff {
                Text("请在 iPhone 设置里打开蓝牙，再回来连车。").font(.footnote)
            } else if car.bluetoothState == .unsupported {
                Text("这台设备无法使用蓝牙连车。").font(.footnote)
            } else if car.bluetoothState == .unknown || car.bluetoothState == .resetting {
                Text("正在检查蓝牙…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("请确认这是你的车",isPresented:$confirmPair,titleVisibility:.visible) {
            Button("开始配对") { car.pair() }
            Button("取消",role:.cancel) {}
        } message: { Text("先把车停稳，再按仪表提示操作。") }
        if car.identity == nil && !car.hits.isEmpty {
            Section("找到的车辆") {
                ForEach(car.hits) { hit in
                    Button { car.connect(hit) } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(hit.modelLabel ?? "附近车辆")
                            Text("核对蓝牙名称尾号 " + hit.name.suffix(4)).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }.disabled(car.isBusy || car.bluetoothState != .poweredOn || car.modifyingVehicle)
                }
            }
        }
    }

    private func openSettings() {
        if let url=URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

struct VehiclePanel: View {
    @ObservedObject var car:VehicleHandshakeModel
    @ObservedObject var metrics:MetricsScreenModel
    @State private var confirmCalibration=false
    @State private var selectedVoltage:Int?
    @State private var selectedProfile:UInt8?
    @State private var pendingProfile:BatteryProfile?
    @State private var clearing=false
    var body: some View {
        NavigationStack {
            List {
                VehicleConnectionSections(car:car,advanced:true)
                Section("仪表") {
                    ForEach([VehicleMetric.disVersion,.disVoltage]) { metric in readRow(metric) }
                    LabeledContent("彩屏固件版本",value:"App 暂时读不到")
                    Button(metrics.refreshing ? "读取中…" : "刷新仪表") { metrics.refresh(car,fields:[.disVersion,.disVoltage]) }.disabled(!metrics.available(car))
                }
                Section("电池") {
                    ForEach([VehicleMetric.soc,.capacity,.profile]) { metric in readRow(metric) }
                    Button("刷新电池") { metrics.refresh(car,fields:[.soc,.capacity,.profile]) }.disabled(!metrics.available(car))
                    if let rawBackup=metrics.history.firstProfile,let backup=BatteryProfile(raw:rawBackup),let profile=metrics.profile {
                        batterySettings(current:profile,backup:backup)
                    }
                    if !metrics.notice.isEmpty { Text(metrics.notice).font(.footnote) }
                    DisclosureGroup("本机电池历史") {
                        ForEach(Array(metrics.history.snapshots.enumerated()),id:\.offset) { _, value in
                            VStack(alignment:.leading) {
                                Text(value.at.formatted(date:.abbreviated,time:.standard))
                                Text([value.soc?.value,value.capacity?.value,value.profile?.value].compactMap{$0}.joined(separator:" · "))
                            }.font(.caption)
                        }
                        Button("清空历史（保留首次档位）",role:.destructive) { clearing=true }
                            .disabled((metrics.history.snapshots.isEmpty && metrics.history.profiles.isEmpty) || car.modifyingVehicle)
                    }
                }
                Section("把手灯光") {
                    NavigationLink("静态调色与本机收藏") { LightPanel(car:car) }
                    Text("在手机上预览和保存配色。").font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("车辆")
            .alert("确认写入电池档位",isPresented:$confirmCalibration,presenting:pendingProfile) { target in
                Button("确认写入",role:.destructive) { pendingProfile=nil; metrics.calibrate(car,target:target) }
                Button("取消",role:.cancel) { pendingProfile=nil }
            } message: { target in
                Text("当前：\(metrics.profile?.label ?? "未知")\n改为：\(target.label)\n按真实电池铭牌选档，停车后再写。选错可能导致电量、续航和充电提示失真。")
            }
            .confirmationDialog("清除读数历史？首次档位会保留。",isPresented:$clearing,titleVisibility:.visible) {
                Button("清空历史",role:.destructive) { metrics.clearHistory() }
            }
            .onChange(of:car.sessionID) { _ in resetBatterySelection() }
            .onChange(of:metrics.profile?.raw) { _ in resetBatterySelection() }
        }
    }
    private func readRow(_ metric:VehicleMetric) -> some View {
        ReadingRow(metric:metric,reading:metrics.history.last[metric],issue:metrics.issues[metric],isFromThisConnection:metrics.currentSessionFields.contains(metric))
    }
    private func batterySettings(current:BatteryProfile,backup:BatteryProfile) -> some View {
        let voltage=selectedVoltage ?? current.voltage
        let selected=selectedProfile.flatMap(BatteryProfile.init(raw:))
        return DisclosureGroup("高级：电池电压和容量") {
            LabeledContent("当前档位",value:current.label)
            LabeledContent("首次读取",value:backup.label)
            Picker("标称电压",selection:Binding(get:{ voltage },set:{ selectedVoltage=$0; selectedProfile=nil })) {
                ForEach(BatteryProfile.voltages,id:\.self) { value in Text("\(value) V").tag(value) }
            }
            Picker("容量",selection:$selectedProfile) {
                Text("选容量档位").tag(UInt8?.none)
                ForEach(BatteryProfile.choices(voltage:voltage),id:\.raw) { option in
                    Text("\(option.capacity) mAh（档位 \(option.index)）").tag(Optional(option.raw))
                }
            }
            Button("应用选中档位",role:.destructive) {
                if let selected,selected.voltage==voltage,selected != current { confirmBattery(selected) }
            }.disabled(selected==nil || selected==current || selected?.voltage != voltage || !metrics.available(car))
            if backup != current {
                Button("恢复首次档位",role:.destructive) { confirmBattery(backup) }.disabled(!metrics.available(car))
            }
        }
    }
    private func confirmBattery(_ target:BatteryProfile) { pendingProfile=target;confirmCalibration=true }
    private func resetBatterySelection() {
        selectedVoltage=nil;selectedProfile=nil;pendingProfile=nil;confirmCalibration=false
    }
}

struct LightPanel: View {
    struct Preset: Codable, Equatable {
        var left:String
        var right:String
    }
    @ObservedObject var car:VehicleHandshakeModel
    @AppStorage("ninebot.lightPresets") private var stored=Data()
    @State private var left=Color.orange
    @State private var right=Color.teal
    @State private var linked=true
    @State private var preview="固定"
    @State private var confirm=false
    @State private var results:[String]=[]
    private var presets:[Preset] { (try? JSONDecoder().decode([Preset].self,from:stored)) ?? [] }
    var body:some View {
        List {
            Section("先在手机上预览") {
                Toggle("左右同步",isOn:$linked)
                ColorPicker("左侧",selection:$left,supportsOpacity:false)
                if !linked { ColorPicker("右侧",selection:$right,supportsOpacity:false) }
                Picker("预览样式",selection:$preview) {
                    Text("固定").tag("固定");Text("呼吸").tag("呼吸");Text("交替").tag("交替")
                }.pickerStyle(.segmented)
                TimelineView(.periodic(from:.now,by:0.125)) { time in
                    let t=time.date.timeIntervalSinceReferenceDate
                    let a=preview=="呼吸" ? 0.4+0.6*(sin(t*4)+1)/2 : preview=="交替" && Int(t*2)%2==0 ? 0.25 : 1
                    let b=preview=="交替" ? (Int(t*2)%2==0 ? 1.0 : 0.25) : a
                    HStack { Capsule().fill(left).opacity(a); Capsule().fill(linked ? left:right).opacity(b) }.frame(height:20)
                }.accessibilityHidden(true)
            }
            Section("本机收藏 · \(presets.count)/8") {
                Button("收藏当前配色") {
                    let choice=Preset(left:hex(left),right:hex(linked ? left:right))
                    if !presets.contains(choice), presets.count<8 { store(presets+[choice]) }
                }.disabled(presets.count>=8)
                ForEach(Array(presets.enumerated()),id:\.offset) { _,p in
                    Button {
                        left=asColor(p.left);right=asColor(p.right);linked=p.left==p.right
                    } label: { HStack { Circle().fill(asColor(p.left)).frame(width:17,height:17);Circle().fill(asColor(p.right)).frame(width:17,height:17);Text(p.left+" / "+p.right) } }
                }.onDelete { offsets in var list=presets;list.remove(atOffsets:offsets);store(list) }
            }
            Section("把颜色应用到车灯") {
                Text("目前只支持固定颜色。应用后看一下左右两边的灯是否真的变色。").font(.footnote).foregroundStyle(.secondary)
                Button("把颜色应用到左右车灯？") { confirm=true }.disabled(!car.isAuthenticated || car.modifyingVehicle)
                ForEach(results,id:\.self) { Text($0).font(.footnote) }
            }
        }.navigationTitle("把手灯光")
        .confirmationDialog("请停车并确认车辆支持把手灯。",isPresented:$confirm,titleVisibility:.visible) {
            Button("应用颜色") { send() }
        }
    }
    private func send() {
        guard car.isAuthenticated,!car.modifyingVehicle,UIApplication.shared.applicationState == .active else { return }
        let token=car.client.metricSessionToken,session=car.sessionID
        let choices:[(VehicleLightSide,String,VehicleLightColor)] = [(.left,"左侧",rgb(hex(left))),(.right,"右侧",rgb(hex(linked ? left:right)))]
        let lifetime=FirmwareOperation()
        car.stockOperation=lifetime;car.writing=true;results=[]
        Task { @MainActor in
            defer { car.stockOperation=nil;car.writing=false }
            for (side,title,color) in choices {
                guard car.sessionID==session, UIApplication.shared.applicationState == .active else { return }
                let outcome:Result<Void,Error> = await withCheckedContinuation { c in
                    car.client.sendStaticLight(side,color:color,session:token,operation:lifetime) { c.resume(returning:$0) }
                }
                guard car.sessionID==session else { return }
                switch outcome {
                case .success: results.append(title+"：已发送，车端效果待确认")
                case .failure(let e): results.append(title+"：未确认 · "+e.localizedDescription)
                }
            }
        }
    }
    private func store(_ presets:[Preset]) { if let data=try? JSONEncoder().encode(presets) { stored=data } }
    private func hex(_ color:Color)->String {
        var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=1
        _=UIColor(color).getRed(&r,green:&g,blue:&b,alpha:&a)
        return String(format:"%02X%02X%02X",Int((r*255).rounded()).clampedColor,Int((g*255).rounded()).clampedColor,Int((b*255).rounded()).clampedColor)
    }
    private func asColor(_ h:String)->Color { let c=rgb(h); return Color(red:Double(c.red)/255,green:Double(c.green)/255,blue:Double(c.blue)/255) }
    private func rgb(_ h:String)->VehicleLightColor {
        let v=UInt32(h,radix:16) ?? 0,r=UInt8(truncatingIfNeeded:v>>16),g=UInt8(truncatingIfNeeded:v>>8),b=UInt8(truncatingIfNeeded:v)
        return .init(red:r,green:g,blue:b,white:StudioDiagnostics.lightWhite(r,g,b))
    }
}
private extension Int { var clampedColor:Int { Swift.min(255,Swift.max(self,0)) } }
