import Foundation
import SwiftUI
import CoreBluetooth
import CryptoKit


/// State machine behind the single screen. Mirrors the fields and methods of
/// `VehicleHandshakeActivity` (selectedFirmware, otaInProgress, light command,
/// custom firmware, report text) with SwiftUI-friendly published state.
@MainActor
final class VehicleHandshakeModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning
        case connecting
        case ready
        case authenticated
        case failed
    }

    struct LogLine: Identifiable, Equatable {
        let id = UUID()
        let time: String
        let text: String
    }

    struct OTAState: Equatable {
        var title: String
        var stage: String
        var percent: Int
        var packetIndex: Int
        var packetCount: Int
        var running: Bool
        var outcome: String?
    }

    // MARK: - Published state

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hits: [VehicleScanner.Hit] = []
    @Published private(set) var statusText = "还没连车"
    @Published private(set) var logLines: [LogLine] = []
    @Published private(set) var identity: VehicleBleClient.Identity?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isPairing = false
    @Published var ota: OTAState?
    @Published private(set) var bluetoothState: CBManagerState = .unknown

    @Published var catalog:ThemeCatalog?
    @Published var themeStatus=""
    @Published var hotspotHint=""
    @Published var wifiWriteSummary=""
    @Published var themePercent=0
    @Published var themeTask:Task<ThemeCatalog,Error>?
    @Published var point:AccessPoint? {
        didSet {themeTask?.cancel();catalog=nil;themeStatus=""}
    }
    @Published var linking=false
    @Published var writing=false
    @Published var channel:(any TFTConnection)?
    @Published var events:[String]=[]
    @Published var progress=0
    var stockOperation:FirmwareOperation?
    @Published var selectedFirmware: String = FirmwareLibrary.mzMixV2
    @Published var alertMessage: String?

    private let scanner = VehicleScanner()
    private let keyStore = PairingKeyStore()
    lazy var client = VehicleBleClient(listener: self)
    private struct SavedVehicle: Codable { let id: UUID; let name: String; let serial: String }
    private let lastKey = "ninebot.lastVehicle.v1"
    private var lastVehicle: SavedVehicle? {
        UserDefaults.standard.data(forKey: lastKey).flatMap { try? JSONDecoder().decode(SavedVehicle.self, from: $0) }
    }
    private var selectedHit: VehicleScanner.Hit?
    private var reconnectSerial: String?
    private var connectionAttempt = UUID()
    private var reconnectInProgress = false
    @Published private(set) var sessionID = UUID()
    @Published var savePairingKeys = UserDefaults.standard.object(forKey: "ninebot.savePairing") as? Bool ?? true {
        didSet { UserDefaults.standard.set(savePairingKeys, forKey: "ninebot.savePairing") }
    }
    var canReconnect: Bool { lastVehicle != nil }
    var modifyingVehicle: Bool { writing || linking || themeTask != nil || isPairing }
    var isConnecting: Bool { phase == .connecting }

    func forgetKeys(all: Bool) {
        guard !modifyingVehicle, all || identity != nil else { return }
        do {
            let serial = all ? nil : identity?.serial
            try keyStore.forget(serial)
            if all || lastVehicle?.serial == serial { UserDefaults.standard.removeObject(forKey: lastKey) }
            objectWillChange.send()
            if identity != nil { disconnect() }
            status(all ? "已清除本机全部车辆密钥" : "已清除本机当前车辆密钥")
        } catch { status("钥匙串删除失败："+error.localizedDescription) }
    }

    func reconnect() {
        guard let last = lastVehicle, !isBusy, !modifyingVehicle, identity == nil, bluetoothState == .poweredOn else { return }
        beginConnect(.init(id:last.id,name:last.name,rssi:0), expectedSerial:last.serial)
    }

    init() {
        scanner.onHits = { [weak self] hits in
            Task { @MainActor in self?.hits = hits }
        }
        scanner.onState = { [weak self] state in
            Task { @MainActor in
                self?.bluetoothState = state
                if state == .poweredOff { self?.status("请先打开 iPhone 蓝牙") }
            }
        }
        scanner.onFinished = { [weak self] unfiltered in
            Task { @MainActor in
                guard let self else { return }
                if self.phase == .scanning {
                    self.phase = self.hits.isEmpty ? .idle : .ready
                }
                if self.hits.isEmpty {
                    self.status(unfiltered
                        ? "没找到附近蓝牙设备，请确认蓝牙已打开"
                        : "没找到车辆。请靠近车辆，点亮仪表后再试。")
                } else {
                    self.status(unfiltered
                        ? "找到附近设备，请确认后选择"
                        : "请选择你的车")
                }
            }
        }
    }

    // MARK: - Derived

    var isBusy: Bool { phase == .scanning || phase == .connecting || isPairing || ota?.running == true }

    var deviceLabel: String {
        guard let identity else { return "未连接" }
        let model = VehicleModelCatalog.displayName(identity.serial) ?? "Ninebot"
        return "\(model) · \(maskedSerial(identity.serial))"
    }


    // MARK: - Scanning / connection

    func scan(unfiltered: Bool) {
        guard !isBusy && !linking && !writing else { return }
        hits = []
        phase = .scanning
        status(unfiltered ? "正在查找附近蓝牙设备…" : "正在找车，请保持仪表亮着…")
        log(unfiltered ? "startUnfilteredScan" : "startScan")
        scanner.start(unfiltered: unfiltered)
    }

    func stopScan() {
        scanner.stop()
        if phase == .scanning { phase = .idle }
    }

    func connect(_ hit: VehicleScanner.Hit) { beginConnect(hit, expectedSerial:nil) }

    private func beginConnect(_ hit: VehicleScanner.Hit, expectedSerial: String?) {
        guard !isBusy, !modifyingVehicle, identity == nil, bluetoothState == .poweredOn else { return }
        selectedHit = hit
        reconnectSerial = expectedSerial
        reconnectInProgress = expectedSerial != nil
        connectionAttempt = UUID()
        let attempt = connectionAttempt
        sessionID = UUID()
        point = nil
        channel?.close()
        channel = nil
        phase = .connecting
        status("正在连接 "+(VehicleModelCatalog.displayName(hit.name) ?? "蓝牙设备")+"…")
        client.connect(identifier: hit.id, advertisedName: hit.name)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard let self, self.connectionAttempt == attempt, self.phase == .connecting else { return }
            let fallback = self.reconnectInProgress
            self.disconnect()
            if fallback { self.scan(unfiltered:false) }
            else { self.status("连接超时，请重新扫描。") }
        }
    }

    func pair() {
        guard let serial = identity?.serial, !isAuthenticated, !modifyingVehicle else { return }
        let current = sessionID
        isPairing = true
        status("正在准备配对…")
        client.pair { [weak self] result in
            Task { @MainActor in
                guard let self, self.sessionID == current, self.identity?.serial == serial else { return }
                self.isPairing = false
                switch result {
                case .success(let key):
                    self.markAuthenticated()
                    if self.savePairingKeys {
                        do { try self.keyStore.save(key, for: serial); self.rememberVehicle() }
                        catch { self.log(error.localizedDescription); self.status("已连车，但没能记住这辆车"); return }
                    }
                    self.status("已连车，可以读取车辆信息")
                case .failure(let error):
                    self.log("配对："+error.localizedDescription)
                    self.status("配对没成功。请点亮仪表，再按提示确认。")
                }
            }
        }
    }

    func disconnect() {
        guard !writing else { return }
        resetConnection("已断开车辆连接")
        client.disconnect()
    }

    private func resetConnection(_ message: String) {
        sessionID = UUID()
        connectionAttempt = UUID()
        selectedHit = nil
        reconnectSerial = nil
        reconnectInProgress = false
        themeTask?.cancel()
        point=nil
        hotspotHint=""
        if !writing {channel?.close();channel=nil}
        isAuthenticated = false
        isPairing = false
        identity = nil
        phase = .failed
        status(message)
    }

    private func rememberVehicle() {
        guard savePairingKeys, let hit = selectedHit, let serial = identity?.serial,
              let info = try? JSONEncoder().encode(SavedVehicle(id:hit.id,name:hit.name,serial:serial)) else { return }
        UserDefaults.standard.set(info, forKey: lastKey)
        objectWillChange.send()
    }

    private func markAuthenticated() {
        isAuthenticated = true
        phase = .authenticated
    }

    private func applyFirmwareForVehicle(_ serial: String) {
        if let profile = FirmwareLibrary.profile(forSerial: serial), profile != selectedFirmware {
            selectedFirmware = profile
            log("自动切换固件方案：\(profile)")
        }
    }

    func attemptStoredLogin() {
        guard !modifyingVehicle, !isAuthenticated, let identity, identity.savedKey,
              let key = keyStore.load(identity.serial) else {
            if self.identity != nil && !isAuthenticated && !modifyingVehicle { status("蓝牙已连上，请先配对这辆车。") }
            return
        }
        let current = sessionID, serial = identity.serial
        isPairing = true
        status("正在核对上次连接的车辆…")
        client.login(identity:identity,key16:key) { [weak self] result in
            Task { @MainActor in
                guard let self, self.sessionID == current, self.identity?.serial == serial else { return }
                self.isPairing = false
                switch result {
                case .success:
                    self.markAuthenticated()
                    self.rememberVehicle()
                    self.status("已连车，可以读取车辆信息")
                case .failure(let error):
                    self.log("验证车辆："+error.localizedDescription)
                    self.status("蓝牙已连上，但没认出这辆车。请重新配对。")
                }
            }
        }
    }

    // MARK: - Helpers

    func status(_ text: String) {
        statusText = text
    }

    func log(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = LogLine(time: formatter.string(from: Date()), text: StudioDiagnostics.redact(text,serial:identity?.serial,password:point?.password,ssid:point?.ssid))
        logLines.append(line)
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    func clearDiagnostics() {
        logLines.removeAll()
        events.removeAll()
    }

    private func maskedSerial(_ serial: String) -> String {
        serial.count >= 4 ? "****" + serial.suffix(4) : "****"
    }
}

// MARK: - VehicleBleClient.Listener

extension VehicleHandshakeModel: VehicleBleClient.Listener {
    nonisolated func onStatus(_ message: String) {
        Task { @MainActor in
            switch message {
            case "正在建立 GATT 连接…": self.status("正在连车…")
            case "GATT 已连接，正在发现服务…", "蓝牙通道已连接，正在识别车辆…": self.status("蓝牙已连上，正在识别车辆…")
            case "正在使用本机保存的密钥认证…": self.status("正在核对上次连接的车辆…")
            case "正在准备临时配对…": self.status("正在准备配对…")
            case "此设备不支持 BLE": self.status("这台设备无法用蓝牙连车。")
            default:
                if message.hasPrefix("车辆断开：") { self.log(message); self.status("车辆已断开。靠近车辆后可重新连接。") }
                else { self.status(message) }
            }
        }
    }

    nonisolated func onLog(_ message: String) {
        if !message.hasPrefix("RX ") && !message.contains("wire=") { Task { @MainActor in self.log(message) } }
    }

    nonisolated func onIdentity(_ identity: VehicleBleClient.Identity) {
        Task { @MainActor in
            guard self.phase == .connecting, self.selectedHit != nil,
                  let current = self.client.currentIdentity,
                  current.serial == identity.serial, current.authParameter == identity.authParameter else { return }
            if let expected = self.reconnectSerial, expected != identity.serial {
                self.disconnect()
                self.status("连到的不是上次那辆车，请重新查找。")
                return
            }
            self.reconnectInProgress = false
            self.identity = identity
            self.applyFirmwareForVehicle(identity.serial)
            self.phase = .ready
            self.status("蓝牙已连上，正在核对车辆…")
            self.attemptStoredLogin()
        }
    }

    nonisolated func onAuthenticated() {
        // Completion closures publish authorization only for their current session.
    }

    nonisolated func onDisconnected(_ reason: String) {
        Task { @MainActor in
            guard self.phase != .scanning else { return }
            if self.selectedHit == nil && self.identity == nil { return }
            let fallback = self.reconnectInProgress
            self.log(reason)
            self.resetConnection("车辆已断开。靠近车辆后可重新连接。")
            if fallback { self.scan(unfiltered:false) }
        }
    }
}

