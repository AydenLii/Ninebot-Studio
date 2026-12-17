import SwiftUI
import CoreBluetooth

@main struct Dashboard: App {
    @AppStorage("ninebot.appearance") private var appearance = "system"
    @AppStorage("ninebot.safetyNotice.acknowledged.v1") private var safetyAcknowledged = false

    var body: some Scene {
        WindowGroup {
            Group {
                if safetyAcknowledged || Self.isScreenPreview {
                    Home()
                } else {
                    StudioSafetyNotice { safetyAcknowledged = true }
                }
            }
            .tint(.teal).preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        }
    }

    private static var isScreenPreview: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--screen")
        #else
        false
        #endif
    }
}

private struct StudioSafetyNotice: View {
    let acknowledge: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("用前请先停车", systemImage: "exclamationmark.shield")
                        .font(.title2.bold())
                    Text("只连接自己的车，第一次连上先看看读数。")
                    Text("刷固件前，确认文件适合你的车型和仪表，并保证供电。文件没损坏，不等于适合这台车。")
                    Text("如果刷坏了不知道怎么恢复，先别刷在用的仪表。")
                    Button("我知道了", action: acknowledge)
                        .buttonStyle(.borderedProminent)
                }
            }.navigationTitle("使用说明")
        }
    }
}

struct Home: View {
    @Environment(\.scenePhase) private var scene
    @StateObject private var car = VehicleHandshakeModel()
    @StateObject private var metrics = MetricsScreenModel()
    @State private var tab = 0
    @State private var didApplyDebugTab=false
    @State private var overviewSession: UUID?
    var body: some View {
        TabView(selection:$tab) {
            NavigationStack {
                List {
                    VehicleConnectionSections(car:car)
                    Section("车辆读数") {
                        if car.identity != nil {
                            ReadingRow(metric:.soc,reading:metrics.history.last[.soc],
                                       issue:metrics.issues[.soc],
                                       isFromThisConnection:metrics.currentSessionFields.contains(.soc))
                            ReadingRow(metric:.disVoltage,reading:metrics.history.last[.disVoltage],
                                       issue:metrics.issues[.disVoltage],
                                       isFromThisConnection:metrics.currentSessionFields.contains(.disVoltage))
                            Button(metrics.refreshing ? "正在读取…" : "刷新读数") { readOverview() }
                                .disabled(!metrics.available(car))
                            Button("查看车辆详情") { tab=1 }
                        } else {
                            Text("连上车后，这里会显示原车计量器的电量。").foregroundStyle(.secondary)
                        }
                    }
                    if car.isAuthenticated {
                        Section("仪表") {
                            Button { tab=2 } label: { Label("换主题",systemImage:"paintpalette") }
                        }
                    }
                }.navigationTitle("我的车")
            }.tag(0).tabItem { Label("首页",systemImage:"house") }
            VehiclePanel(car:car,metrics:metrics).tag(1).tabItem { Label("车辆",systemImage:"speedometer") }
            ThemePanel(car:car,isSelected:tab==2,connectVehicle:{tab=0}).tag(2).tabItem { Label("主题",systemImage:"paintpalette") }
            FirmwareHub(car:car).tag(3).tabItem { Label("固件",systemImage:"cpu") }
            SettingsPanel(car:car,metrics:metrics).tag(4).tabItem { Label("设置",systemImage:"gearshape") }
        }
        .onAppear {
#if DEBUG
            if !didApplyDebugTab, let i=ProcessInfo.processInfo.arguments.firstIndex(of:"--screen"),
               ProcessInfo.processInfo.arguments.indices.contains(i+1),
               let requested=Int(ProcessInfo.processInfo.arguments[i+1]), (0...4).contains(requested) { tab=requested }
            didApplyDebugTab=true
#endif
        }
        .onChange(of:car.sessionID) { _ in
            metrics.connectionChanged(car.identity?.serial)
            overviewSession=nil
        }
        .onChange(of:car.isAuthenticated) { _ in readOverviewIfNeeded() }
        .onChange(of:car.linking) { _ in readOverviewIfNeeded() }
        .onChange(of:car.identity?.serial) { metrics.attach($0) }
        .onChange(of:scene){ phase in
            if phase == .active { readOverviewIfNeeded() }
            if phase == .background {
                metrics.cancel()
                car.stockOperation?.cancel()
                car.themeTask?.cancel()
                car.catalog=nil
                car.themeStatus=""
                if !car.writing {car.channel?.close();car.channel=nil}
            }
        }
    }
    private func readOverview() {
        metrics.refresh(car,fields:[.soc,.disVoltage])
    }
    private func readOverviewIfNeeded() {
        guard scene == .active,overviewSession != car.sessionID, metrics.available(car) else { return }
        overviewSession=car.sessionID
        readOverview()
    }

}

struct SettingsPanel: View {
    @ObservedObject var car: VehicleHandshakeModel
    @ObservedObject var metrics: MetricsScreenModel
    @AppStorage("ninebot.appearance") private var appearance = "system"
    @State private var confirmForget = false
    @State private var forgetAll = false
    @State private var testResults: [(String,Bool)] = []
    @State private var prefix = ""
    @State private var showReport = false
    @State private var showSafety = false
    var body: some View {
        NavigationStack {
            List {
                Section("外观") {
                    Picker("显示模式",selection:$appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                }
                Section("记住车辆") {
                    Toggle("保存新的配对密钥",isOn:$car.savePairingKeys).disabled(car.modifyingVehicle)
                    Text("关闭后不会保存新的密钥。已有密钥可在这里移除。").font(.footnote).foregroundStyle(.secondary)
                    Button("忘记当前车辆",role:.destructive) { forgetAll=false; confirmForget=true }
                        .disabled(car.identity == nil || car.modifyingVehicle)
                    Button("清除全部已保存车辆",role:.destructive) { forgetAll=true; confirmForget=true }
                        .disabled(car.modifyingVehicle)
                    TextField("输入车辆前缀（如 2PDE）",text:$prefix).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    if !prefix.isEmpty {
                        Text(VehicleModelCatalog.find(prefix)?.displayName ?? "未知前缀").foregroundStyle(.secondary)
                    }
                }
                Section("离线检查") {
                    Button("检查 App 是否正常") { testResults = StudioDiagnostics.checks() }
                    ForEach(testResults.indices,id:\.self) { i in
                        Label(testResults[i].0, systemImage:testResults[i].1 ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(testResults[i].1 ? Color.teal : .red)
                    }
                }
                diagnosticsSection
                Section("问题排查") {
                    Button("查看诊断报告") { showReport = true }
                    ShareLink(item:car.diagnosticReport) { Label("分享诊断报告（已隐藏敏感信息）",systemImage:"square.and.arrow.up") }
                    Button("清除日志",role:.destructive) { car.clearDiagnostics() }
                    ForEach(car.logLines.reversed()) { line in
                        VStack(alignment:.leading) { Text(line.time).font(.caption.monospacedDigit());Text(line.text).font(.footnote) }
                    }
                }
                Section("关于") {
                    LabeledContent("Ninebot Studio",value:"0.4.0")
                    Button("查看使用说明") { showSafety = true }
                    Text("文件上写的版本，不是车辆现在运行的版本。").font(.footnote)
                }
            }.navigationTitle("我的")
            .sheet(isPresented:$showReport) {
                NavigationStack {
                    ScrollView {
                        Text(car.diagnosticReport).font(.footnote.monospaced())
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding()
                    }.navigationTitle("脱敏报告").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction) { Button("关闭") { showReport=false } }
                        ToolbarItem(placement:.primaryAction) { ShareLink(item:car.diagnosticReport) }
                    }
                }
            }
            .sheet(isPresented:$showSafety) { StudioSafetyNotice { showSafety=false } }

            .confirmationDialog("仅删除本机钥匙串记录，不清除车端数据。",isPresented:$confirmForget,titleVisibility:.visible) {
                Button("确认清除",role:.destructive) { car.forgetKeys(all:forgetAll) }
            }
        }
    }

    private var diagnosticsSection: some View {
        Section("只读诊断") {
            ForEach(VehicleMetric.allCases) { metric in
                MetricDiagnosticActions(
                    title: metric.title,
                    reading: metrics.history.last[metric],
                    issue: metrics.issues[metric],
                    canRefresh: metrics.available(car)
                ) {
                    metrics.refresh(car, fields: [metric])
                }
            }
        }
    }
}

private struct MetricDiagnosticActions: View {
    let title: String
    let reading: VehicleReading?
    let issue: String?
    let canRefresh: Bool
    let refresh: () -> Void

    var body: some View {
        Group {
            Button("查询："+title, action: refresh)
                .disabled(!canRefresh)
            if let reading {
                Text(Self.display(reading))
                    .font(.caption.monospaced())
            }
            if let issue {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func display(_ reading: VehicleReading) -> String {
        let decoded = reading.value ?? "无效读数"
        return "\(reading.rawHex) · \(reading.raw) · \(decoded)"
    }
}

extension VehicleHandshakeModel {
    var diagnosticReport:String {
        "Ninebot Studio 0.4.0 · 脱敏诊断\n" + logLines.map { $0.time+" · "+$0.text }.joined(separator:"\n")
    }
}
