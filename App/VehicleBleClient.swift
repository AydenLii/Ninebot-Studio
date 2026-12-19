import Foundation
import CoreBluetooth


/// 1:1 port of `com.reawork.tftpatcher.VehicleBleClient`.
///
/// Same responsibilities as the Android class: GATT connection, Encryption2
/// handshake, pairing, authentication, DIS/TFT IAP flashing and the handle-light
/// command. `CompletableFuture` became completion handlers; everything else
/// (frame layout, counters, timeouts, retry rules) is copied verbatim.
public final class VehicleBleClient: NSObject {
    // MARK: - Listener contracts (Android inner interfaces)

    public protocol Listener: AnyObject {
        func onStatus(_ message: String)
        func onLog(_ message: String)
        func onIdentity(_ identity: Identity)
        func onAuthenticated()
        func onDisconnected(_ reason: String)
    }

    public protocol DisOtaListener: AnyObject {
        func onStage(_ message: String)
        func onProgress(percent: Int, packetIndex: Int, packetCount: Int)
    }

    public protocol TftOtaListener: AnyObject {
        func onStage(_ message: String)
        func onProgress(percent: Int, packetIndex: Int, packetCount: Int)
    }

    public struct Identity {
        public let savedKey: Bool
        public let authParameter: [UInt8]
        public let serialBytes: [UInt8]
        public let serial: String
    }

    public enum Failure: Error, LocalizedError {
        case message(String)
        case timeout
        case bluetoothUnavailable

        public var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .timeout: return "车辆响应超时"
            case .bluetoothUnavailable: return "蓝牙不可用"
            }
        }
    }

    // MARK: - Constants (Android fields)

    private static let serviceNordic = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    private static let txNordic = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private static let rxNordic = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")
    private static let serviceNinebot = CBUUID(string: "6e400001-0000-0000-006e-696e65626f74")
    private static let txNinebot = CBUUID(string: "6e400002-0000-0000-006e-696e65626f74")
    private static let rxNinebot = CBUUID(string: "6e400003-0000-0000-006e-696e65626f74")
    private static let cccd = CBUUID(string: "00002902-0000-1000-8000-00805f9b34fb")

    private weak var listener: Listener?

    private let stateQueue = DispatchQueue(label: "vehicle-ble.state")
    private let workQueue = DispatchQueue(label: "vehicle-ble.work", qos: .userInitiated)
    private let cbQueue = DispatchQueue(label: "vehicle-ble.cb")
    /// Completions are delivered here, never on `stateQueue`. Delivering them on
    /// the state queue made the receiver's `stateQueue.sync` a re-entrant
    /// dispatch_sync, which aborts with SIGTRAP (EXC_BREAKPOINT) on iOS 17.
    private let callbackQueue = DispatchQueue(label: "vehicle-ble.callback")
    private let writeQueue = DispatchQueue(label: "vehicle-ble.write")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    /// Every notify/indicate characteristic we found (Nordic and vendor layouts
    /// both exist on this vehicle); all are subscribed so a reply cannot be lost
    /// because it arrived on the other service.
    private var receiveChars: [CBCharacteristic] = []
    /// How many services still owe a characteristics callback before the link
    /// can be considered "all characteristics known".
    private var pendingServiceDiscoveries = 0
    private var primaryServiceUUID: CBUUID?
    /// The service not in use; tried once if the preferred one never answers.
    private var alternateService: CBService?
    private var expectedTxUUID = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private var expectedRxUUID = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var supportsWriteWithResponse = false

    private var encryption: NinebotEncryption2?
    private var counter = 2
    private var highestReceived = -1
    private var pending: Pending?
    private var nextPendingID = 1
    private var parser = NinebotFrameBuffer()
    private var authenticated = false
    private var otaInProgress = false
    private var metricWriteSession: Int?
    private let writeLock = NSLock()
    private var writeCompletion: ((Error?) -> Void)?
    private var pendingWriteType: CBCharacteristicWriteType?
    private var deferredConnection: UUID?
    /// Set while the user intends to stay connected; a disconnect that arrives
    /// during the handshake must not be reported as a normal teardown.
    private var wantsConnection = false
    /// Prevents the previous link's late callbacks from starting a second
    /// handshake on the new connection.
    private var handshakeToken = 0
    private var handshakeStartedToken = -1
    /// Peripherals we cancelled on purpose; their late disconnect callbacks are
    /// ignored so they cannot tear down the connection that replaced them.
    private var superseded: Set<UUID> = []
    private var connectingName: String?
    private var connectCompletion: ((Error?) -> Void)?

    private var savedKey = false
    private var authParameter: [UInt8]?
    private var serialBytes: [UInt8]?
    private var serial: String?
    private var deviceName: String = ""

    public init(listener: Listener) {
        self.listener = listener
        super.init()
        central = CBCentralManager(delegate: self, queue: cbQueue)
    }

    // MARK: - Public state (Android getters)

    public var isAuthenticated: Bool { stateQueue.sync { authenticated } }
    public var isOtaInProgress: Bool { stateQueue.sync { otaInProgress } }
    public var hasSavedKey: Bool { stateQueue.sync { savedKey } }
    public var maskedSerial: String {
        stateQueue.sync {
            guard let serial, serial.count >= 4 else { return "****" }
            return "****" + serial.suffix(4)
        }
    }

    public var currentIdentity: Identity? {
        stateQueue.sync {
            guard let authParameter, let serialBytes, let serial else { return nil }
            return Identity(savedKey: savedKey, authParameter: authParameter, serialBytes: serialBytes, serial: serial)
        }
    }

    // MARK: - Connect / disconnect

    public func connect(identifier: UUID, advertisedName: String?) {
        stateQueue.sync {
            parser.reset()
            counter = 2
            highestReceived = -1
            authenticated = false
            failPendingLocked(Failure.message("车辆会话已更换"))
            savedKey = false
            serial = nil
            serialBytes = nil
            authParameter = nil
            metricWriteSession = nil
            wantsConnection = true
            handshakeToken += 1
            metricWriteSession = nil
            receiveChars = []
            pendingServiceDiscoveries = 0
            primaryServiceUUID = nil
            alternateService = nil
            rx = nil
            tx = nil
            supportsWriteWithResponse = false
            deviceName = advertisedName ?? ""
        }

        guard !deviceName.isEmpty else {
            dispatchFailure("蓝牙广播名称不可用，无法派生 Encryption2 初始密钥")
            return
        }
        listener?.onLog("已选择蓝牙设备")
        listener?.onStatus("正在建立 GATT 连接…")

        cbQueue.async {
            // A previous session may still be tearing down; drop it first so the
            // new connect is not cancelled by the old peripheral's disconnect.
            if let previous = self.peripheral {
                self.superseded.insert(previous.identifier)
                self.central.cancelPeripheralConnection(previous)
                self.peripheral = nil
            }
            self.deferredConnection = identifier
            self.connectWhenReady()
        }
    }

    // The scanner and this client have separate CBCentralManagers.
    private func connectWhenReady() {
        guard let identifier = deferredConnection else { return }
        switch central.state {
        case .unknown, .resetting: return
        case .poweredOn: break
        default:
            deferredConnection = nil
            dispatchFailure(central.state == .unauthorized ? "请在系统设置中允许蓝牙权限" : "蓝牙不可用，请检查系统蓝牙")
            return
        }
        deferredConnection = nil
        guard let target = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
            dispatchFailure("找不到该 BLE 设备，请重新扫描")
            return
        }
        peripheral = target
        target.delegate = self
        central.connect(target, options: nil)
    }

    public func disconnect() {
        disconnect(reason: "已断开车辆连接")
    }

    private func disconnect(reason: String) {
        stateQueue.async {
            self.wantsConnection = false
            self.handshakeToken += 1
            self.authenticated = false
            self.metricWriteSession = nil
            self.savedKey = false
            self.serial = nil
            self.serialBytes = nil
            self.authParameter = nil
            self.failPendingLocked(Failure.message("Bluetooth disconnected"))
            self.parser.reset()
            self.receiveChars = []
            self.pendingServiceDiscoveries = 0
        }
        cbQueue.async {
            self.deferredConnection = nil
            if let peripheral = self.peripheral {
                self.central.cancelPeripheralConnection(peripheral)
            }
            self.tx = nil
            self.rx = nil
            self.supportsWriteWithResponse = false
        }
        listener?.onDisconnected(reason)
    }

    public func close() {
        disconnect()
    }

    // MARK: - Pre-communication (0x5B)

    public func precomm(completion: @escaping (Result<Identity, Error>) -> Void) {
        let generation = stateQueue.sync { handshakeToken }
        let plain: [UInt8] = [0x5A, 0xA5, 0x00, 0x3E, 0x04, 0x5B, 0x00]
        performRequest(
            plain: plain,
            initial: true,
            predicate: { $0.count >= 37 && $0[3] == 0x04 && $0[5] == 0x5B },
            timeout: 4
        ) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let frame):
                guard frame.count >= 37 else {
                    completion(.failure(Failure.message("车辆未返回有效的 14 字节序列号")))
                    return
                }
                let saved = frame[6] != 0
                let auth = Array(frame[7..<23])
                let serialBytes = Array(frame[23..<37])
                let serial = String(bytes: serialBytes, encoding: .ascii)?
                    .replacingOccurrences(of: "\0", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased() ?? ""
                guard VehicleModelCatalog.isValidVehicleSerial(serial) else {
                    completion(.failure(Failure.message("车辆未返回有效的 14 字节序列号")))
                    return
                }
                let accepted = self.stateQueue.sync {
                    guard self.handshakeToken == generation, self.wantsConnection else { return false }
                    self.savedKey = saved
                    self.authParameter = auth
                    self.serialBytes = serialBytes
                    self.serial = serial
                    self.counter = 2
                    self.highestReceived = -1
                    return true
                }
                guard accepted else { completion(.failure(Failure.message("车辆会话已更换"))); return }
                let identity = Identity(savedKey: saved, authParameter: auth, serialBytes: serialBytes, serial: serial)
                self.listener?.onIdentity(identity)
                completion(.success(identity))
            }
        }
    }

    // MARK: - Login / pair

    public func login(key16: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        if let identity = currentIdentity {
            login(identity: identity, key16: key16, completion: completion)
            return
        }
        precomm { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let identity):
                self.login(identity: identity, key16: key16, completion: completion)
            }
        }
    }

    /// Android `login(Identity, key16)`.
    public func login(
        identity: Identity,
        key16: [UInt8],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard identity.savedKey else {
            completion(.failure(Failure.message("车辆没有已保存的 BLE 密码，请先临时配对")))
            return
        }
        listener?.onStatus("正在使用本机保存的密钥认证…")
        do {
            try stateQueue.sync {
                try self.encryption?.establish(password16: key16, auth16: identity.authParameter)
                self.counter = max(2, self.counter)
                self.highestReceived = -1
            }
        } catch {
            completion(.failure(error))
            return
        }
        authenticate(serialBytes: identity.serialBytes, completion: completion)
    }

    public func pair(completion: @escaping (Result<[UInt8], Error>) -> Void) {
        // Android's UI passes the identity it already got from the automatic
        // 0x5B handshake (`client.pair(currentIdentity)`). Re-sending 0x5B would
        // consume another counter value and reset the vehicle's state machine.
        if let identity = currentIdentity {
            pair(identity: identity, completion: completion)
            return
        }
        precomm { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let identity):
                self.pair(identity: identity, completion: completion)
            }
        }
    }

    private func pair(identity: Identity, completion: @escaping (Result<[UInt8], Error>) -> Void) {
        workQueue.async {
            var secret = NinebotEncryption2.randomBytes(32)
            do {
                try self.stateQueue.sync {
                    try self.encryption?.establish(password16: Array(secret[0..<16]), auth16: identity.authParameter)
                    self.counter = max(2, self.counter)
                    self.highestReceived = -1
                }
            } catch {
                completion(.failure(error))
                return
            }

            self.listener?.onStatus("正在准备临时配对…")
            for _ in 0..<3 {
                do {
                    try self.sendEncryptedNoWait(
                        NinebotFrames.boardPlainFrame(
                            board: 0x04,
                            command: 0x5D,
                            index: 0,
                            data: identity.serialBytes
                        ),
                        wait: NinebotFrames.iapGattCallbackWait
                    )
                } catch {
                    completion(.failure(error))
                    return
                }
                Thread.sleep(forTimeInterval: 0.510)
            }

            do {
                try self.stateQueue.sync {
                    try self.encryption?.establishPairing(auth16: identity.authParameter)
                    self.highestReceived = -1
                }
            } catch {
                completion(.failure(error))
                return
            }

            var request = StateRequest(
                plain: NinebotFrames.boardPlainFrame(
                    board: 0x04,
                    command: 0x5C,
                    index: 0,
                    data: secret
                ),
                initial: false,
                predicate: { $0.count >= 7 && $0[3] == 0x04 && $0[5] == 0x5C && $0[6] != 0 },
                timeout: 60
            )
            request.interim = { [weak self] frame in
                if frame.count >= 7, frame[6] == 0 {
                    self?.listener?.onStatus("请在车辆按键上确认配对，最多等待 60 秒…")
                }
            }
            self.listener?.onStatus("配对请求已发送，请在车辆按键上确认…")

            do {
                let reply = try self.perform(request)
                guard reply.count >= 7, reply[6] == 1 else {
                    completion(.failure(Failure.message("车辆拒绝临时配对")))
                    return
                }
                try self.stateQueue.sync {
                    try self.encryption?.establish(password16: Array(secret[0..<16]), auth16: identity.authParameter)
                }
                self.authenticate(serialBytes: identity.serialBytes) { result in
                    switch result {
                    case .success:
                        let key = Array(secret[0..<16])
                        for index in 0..<secret.count { secret[index] = 0 }
                        completion(.success(key))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func authenticate(serialBytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        let token = stateQueue.sync { handshakeToken }
        let (defaultWithoutResponse, allowWithResponse) = cbQueue.sync {
            (writeType == .withoutResponse, supportsWriteWithResponse)
        }
        let plan = NinebotFrames.authAttempts(
            defaultWithoutResponse: defaultWithoutResponse,
            supportsWithResponse: allowWithResponse
        )
        authenticate(serialBytes: serialBytes, token: token, plan: plan, index: 0, completion: completion)
    }

    private func authenticate(
        serialBytes: [UInt8],
        token: Int,
        plan: [(useWithResponse: Bool, timeout: TimeInterval)],
        index: Int,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let attempt = plan[index]
        let preferredWriteType: CBCharacteristicWriteType = attempt.useWithResponse ? .withResponse : .withoutResponse
        performRequest(
            plain: NinebotFrames.boardPlainFrame(board: 0x04, command: 0x5D, index: 0, data: serialBytes),
            initial: false,
            predicate: { $0.count >= 7 && $0[3] == 0x04 && $0[5] == 0x5D },
            timeout: attempt.timeout,
            disconnectOnTimeout: false,
            preferredWriteType: preferredWriteType
        ) { result in
            switch result {
            case .failure(let error):
                if case Failure.timeout = error,
                   index + 1 < plan.count,
                   self.stateQueue.sync(execute: { self.handshakeToken == token && self.wantsConnection }) {
                    let next = plan[index + 1]
                    let modeNote = next.useWithResponse && !attempt.useWithResponse ? "，改用有应答写入" : ""
                    self.listener?.onLog("0x5D 认证无应答，正在重试（\(index + 2)/\(plan.count)\(modeNote)）")
                    self.authenticate(serialBytes: serialBytes, token: token, plan: plan, index: index + 1, completion: completion)
                    return
                }
                completion(.failure(error))
            case .success(let frame):
                guard frame.count >= 7, frame[6] == 1 else {
                    completion(.failure(Failure.message("车辆拒绝认证")))
                    return
                }
                self.stateQueue.sync { self.authenticated = true }
                self.listener?.onAuthenticated()
                completion(.success(()))
            }
        }
    }

    // MARK: - Request machinery

    private struct StateRequest {
        let plain: [UInt8]
        let initial: Bool
        let predicate: ([UInt8]) -> Bool
        let timeout: TimeInterval
        var interim: (([UInt8]) -> Void)?
        var hotspot: HotspotField?
    }

    private final class PendingBox {
        let completion: (Result<[UInt8], Error>) -> Void
        let predicate: ([UInt8]) -> Bool
        var interim: (([UInt8]) -> Void)?

        init(completion: @escaping (Result<[UInt8], Error>) -> Void, predicate: @escaping ([UInt8]) -> Bool) {
            self.completion = completion
            self.predicate = predicate
        }
    }

    private func performRequest(
        plain: [UInt8],
        initial: Bool,
        predicate: @escaping ([UInt8]) -> Bool,
        timeout: TimeInterval,
        expectedMetricToken: Int? = nil,
        metricWrite: Bool = false,
        hotspot: HotspotField? = nil,
        disconnectOnTimeout: Bool = true,
        preferredWriteType: CBCharacteristicWriteType? = nil,
        interim: (([UInt8]) -> Void)? = nil,
        completion: @escaping (Result<[UInt8], Error>) -> Void
    ) {
        stateQueue.async {
            if let expectedMetricToken {
                guard expectedMetricToken == self.handshakeToken, self.authenticated, !self.otaInProgress,
                      (metricWrite ? self.metricWriteSession == expectedMetricToken : self.metricWriteSession == nil) else {
                    self.deliver(.failure(Failure.message("车辆会话已更换、未认证或正在更新")), to: completion)
                    return
                }
            }
            guard self.pending == nil else {
                self.deliver(.failure(Failure.message("上一条 BLE 请求尚未完成")), to: completion)
                return
            }
            let id = self.nextPendingID
            self.nextPendingID += 1
            let box = PendingBox(completion: completion, predicate: predicate)
            box.interim = interim
            self.pending = Pending(id: id, initial: initial, box: box)

            do {
                if initial {
                    try self.sendInitialLocked(plain, preferredWriteType: preferredWriteType)
                } else {
                    try self.sendEncryptedLocked(plain, preferredWriteType: preferredWriteType)
                }
            } catch {
                self.pending = nil
                self.deliver(.failure(error), to: completion)
                return
            }

            self.stateQueue.asyncAfter(deadline: .now() + timeout) {
                guard let pending = self.pending, pending.id == id else { return }
                self.pending = nil
                if let hotspot {
                    self.deliver(.failure(HotspotField.ReplyTimeout(field: hotspot)), to: pending.box.completion)
                    return
                }
                self.deliver(.failure(Failure.timeout), to: pending.box.completion)
                // PRE_COMM, authentication, and metric queries handle timeout recovery
                // without tearing down the GATT connection.
                if pending.initial || !disconnectOnTimeout || expectedMetricToken != nil { return }
                self.authenticated = false
                self.dispatchFailure("车辆响应超时，已断开连接")
            }
        }
    }

    private func perform(_ request: StateRequest, session: Int? = nil) throws -> [UInt8] {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        performRequest(
            plain: request.plain,
            initial: request.initial,
            predicate: request.predicate,
            timeout: request.timeout,
            expectedMetricToken: session,
            hotspot: request.hotspot,
            interim: request.interim
        ) { result in
            box.set(result)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + request.timeout + 2) == .timedOut {
            throw Failure.timeout
        }
        guard let result = box.get() else { throw Failure.timeout }
        return try result.get()
    }

    private struct Pending {
        let id: Int
        let initial: Bool
        let box: PendingBox
    }

    private func dispatchLocked(_ wire: [UInt8]) {
        guard let pending, let encryption else { return }
        do {
            let plain: [UInt8]
            if pending.initial {
                plain = try encryption.decryptInitial(wire)
            } else {
                let decoded = try encryption.decryptFrame(wire)
                guard decoded.valid else {
                    throw Failure.message("车辆响应 MAC 校验失败")
                }
                guard decoded.counter > highestReceived else { return }
                highestReceived = decoded.counter
                counter = max(counter, decoded.counter + 1)
                plain = decoded.plain
            }
            guard plain.count >= 7, plain.count == Int(plain[2]) + 7 else {
                throw Failure.message("车辆响应长度字段不一致")
            }
            if pending.box.predicate(plain) {
                self.pending = nil
                self.deliver(.success(plain), to: pending.box.completion)
            } else if let interim = pending.box.interim {
                interim(plain)
            } else {
                listener?.onLog("收到未匹配帧 src=0x\(String(plain[3], radix: 16)) dst=0x\(String(plain[4], radix: 16)) cmd=0x\(String(plain[5], radix: 16)) idx=0x\(String(plain[6], radix: 16)) len=\(plain[2])")
            }
        } catch {
            // Java lets the throw escape `handleNotification`, which calls
            // fail(): log, disconnect, notify. Same here — a frame we cannot
            // decrypt means the link state is unknown, not just this request.
            self.pending = nil
            let message = (error as? Failure)?.errorDescription ?? error.localizedDescription
            self.deliver(.failure(error), to: pending.box.completion)
            self.dispatchFailure("处理车辆通知失败：\(message)")
        }
    }

    /// Runs a completion off `stateQueue`.
    private func deliver<T>(_ value: T, to completion: @escaping (T) -> Void) {
        callbackQueue.async { completion(value) }
    }

    private func failPendingLocked(_ error: Error) {
        guard let pending else { return }
        self.pending = nil
        deliver(.failure(error), to: pending.box.completion)
    }

    // MARK: - Sending

    private func sendInitialLocked(_ plain: [UInt8], preferredWriteType: CBCharacteristicWriteType? = nil) throws {
        guard let encryption else { throw Failure.message("Encryption2 未初始化") }
        let wire = try encryption.encryptInitial(plain)
        try writeWire(wire, wait: 1.5, preferredWriteType: preferredWriteType)
    }

    private func sendEncryptedLocked(_ plain: [UInt8], preferredWriteType: CBCharacteristicWriteType? = nil) throws {
        guard let encryption else { throw Failure.message("Encryption2 未初始化") }
        let value = counter
        guard value <= 0xFFFF else { throw Failure.message("Encryption2 计数器已用尽") }
        counter += 1
        let wire = try encryption.encryptFrame(counter: value, plainFrame: plain)
        try writeWire(wire, wait: 1.5, preferredWriteType: preferredWriteType)
    }

    private func sendEncryptedNoWait(_ plain: [UInt8], wait: TimeInterval) throws {
        // Encrypt on the state queue, write outside it: the write blocks on a
        // GATT callback and must never hold the crypto lock.
        let wire = try stateQueue.sync { () throws -> [UInt8] in
            guard let encryption else { throw Failure.message("Encryption2 未初始化") }
            let value = counter
            guard value <= 0xFFFF else { throw Failure.message("Encryption2 计数器已用尽") }
            counter += 1
            return try encryption.encryptFrame(counter: value, plainFrame: plain)
        }
        try writeWire(wire, wait: wait)
    }

    private func sendNoWait(_ plain: [UInt8]) throws {
        try sendEncryptedNoWait(plain, wait: NinebotFrames.iapGattCallbackWait)
    }

    /// Chunked write on `writeQueue`; the CoreBluetooth callbacks arrive on
    /// `cbQueue`, so the semaphores below cannot deadlock.
    /// Writes one complete wire frame.
    ///
    /// The Ninebot UART write characteristic is write-without-response (the real
    /// traffic log shows `tx properties=12`). `writeValue` on a without-response
    /// characteristic is asynchronous and can be silently dropped by the
    /// controller, so — like the dashboard client — this honours
    /// `canSendWriteWithoutResponse` and waits for `peripheralIsReady(toSend…)`
    /// instead of assuming the buffer is free.
    private func writeWire(
        _ wire: [UInt8],
        wait: TimeInterval,
        preferredWriteType: CBCharacteristicWriteType? = nil
    ) throws {
        try writeQueue.sync {
            guard let peripheral, let tx else {
                throw Failure.message("蓝牙写入通道不可用")
            }
            let type = preferredWriteType ?? writeType
            let chunks = NinebotFrames.bleWriteChunks(
                wire,
                maximumLength: peripheral.maximumWriteValueLength(for: type)
            )

            for (index, bytes) in chunks.enumerated() {
                let chunk = Data(bytes)

                if type == .withoutResponse {
                    if !peripheral.canSendWriteWithoutResponse {
                        listener?.onLog("写缓冲已满，等待 peripheralIsReady")
                        let ready = DispatchSemaphore(value: 0)
                        writeLock.lock()
                        pendingWriteType = .withoutResponse
                        writeCompletion = { _ in ready.signal() }
                        writeLock.unlock()
                        if !peripheral.canSendWriteWithoutResponse { _ = ready.wait(timeout: .now() + 2) }
                        writeLock.lock(); writeCompletion = nil; pendingWriteType = nil; writeLock.unlock()
                    }
                    let ready = peripheral.canSendWriteWithoutResponse
                    guard ready else { throw Failure.message("蓝牙发送缓冲区仍满，已停止发送") }
                    peripheral.writeValue(chunk, for: tx, type: .withoutResponse)
                    listener?.onLog("TX \(chunk.count)B noResponse ready=\(ready)")
                    if index + 1 < chunks.count {
                        Thread.sleep(forTimeInterval: NinebotFrames.tftSmallPacketInterval)
                    }
                    continue
                }

                let semaphore = DispatchSemaphore(value: 0)
                let result = ResultBox()
                writeLock.lock()
                pendingWriteType = type
                writeCompletion = { error in
                    if let error { result.set(.failure(error)) }
                    else { result.set(.success([])) }
                    semaphore.signal()
                }
                writeLock.unlock()
                peripheral.writeValue(chunk, for: tx, type: type)
                listener?.onLog("TX \(chunk.count)B response")
                if semaphore.wait(timeout: .now() + max(wait, 3)) == .timedOut {
                    writeLock.lock(); writeCompletion = nil; pendingWriteType = nil; writeLock.unlock()
                    listener?.onLog("GATT write 无回调（\(Int(max(wait, 3)))s）")
                    throw Failure.timeout
                }
                guard let reply = result.get() else { throw Failure.timeout }
                _ = try reply.get()
            }
        }
    }

    // MARK: - Helpers

    private func iapRequest(
        board: UInt8,
        command: UInt8,
        index: UInt8,
        data: [UInt8],
        timeout: TimeInterval,
        stage: String,
        minimumAckIndex: Int
    ) throws -> [UInt8] {
        let plain = NinebotFrames.boardPlainFrame(board: board, command: command, index: index, data: data)
        do {
            return try perform(StateRequest(
                plain: plain,
                initial: false,
                predicate: { frame in
                    guard frame.count >= 7 else { return false }
                    return frame[3] == board
                        && frame[4] == NinebotFrames.protocol2BTID
                        && NinebotFrames.isIAPAckCommand(frame[5])
                        && NinebotFrames.isMatchingIAPAck(frame, minimumAckIndex: minimumAckIndex)
                },
                timeout: timeout
            ))
        } catch {
            throw Failure.message("\(stage) 失败：\(error.localizedDescription)")
        }
    }

    private func requireIapSuccess(_ response: [UInt8], stage: String) throws {
        guard response.count >= 7 else { throw Failure.message("\(stage) 应答过短") }
        let status = response[6]
        guard status == 0 else {
            throw Failure.message("\(stage) 被设备拒绝，status=\(status)")
        }
    }

    private func dispatchFailure(_ message: String) {
        listener?.onLog(message)
        disconnect(reason: message)
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<[UInt8], Error>?

        func set(_ result: Result<[UInt8], Error>) {
            lock.lock(); value = result; lock.unlock()
        }

        func get() -> Result<[UInt8], Error>? {
            lock.lock(); defer { lock.unlock() }; return value
        }
    }
}

// MARK: - CoreBluetooth

extension VehicleBleClient: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if deferredConnection != nil { connectWhenReady(); return }
        switch central.state {
        case .poweredOn: listener?.onLog("蓝牙已就绪")
        case .unauthorized: listener?.onStatus("蓝牙权限被拒绝，请在系统设置中允许")
        case .poweredOff: listener?.onStatus("请先开启系统蓝牙")
        case .unsupported: listener?.onStatus("此设备不支持 BLE")
        default: listener?.onStatus("蓝牙状态异常")
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        superseded.remove(peripheral.identifier)
        listener?.onLog("GATT 已连接 \(peripheral.identifier.uuidString.prefix(8)) maxWrite=\(peripheral.maximumWriteValueLength(for: .withoutResponse))B")
        listener?.onStatus("GATT 已连接，正在发现服务…")
        peripheral.delegate = self
        // Android: requestMtu(517) than discoverServices(); iOS negotiates the
        // MTU itself, so discovery starts right away.
        peripheral.discoverServices([
            VehicleBleClient.serviceNordic,
            VehicleBleClient.serviceNinebot
        ])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard self.peripheral == peripheral else { return }
        dispatchFailure("GATT 连接失败：\(error?.localizedDescription ?? "未知错误")")
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        if superseded.remove(peripheral.identifier) != nil { return }
        // Only the current peripheral matters; a stale one (replaced by a new
        // connect) must not clear the live link.
        guard self.peripheral === peripheral else { return }
        tx = nil
        rx = nil
        self.peripheral = nil
        let wants = stateQueue.sync { wantsConnection }
        stateQueue.sync {
            self.authenticated = false
            self.handshakeToken += 1
            self.metricWriteSession = nil
            self.failPendingLocked(Failure.message("车辆蓝牙已断开"))
        }
        guard wants else { return }
        listener?.onStatus("车辆断开：\(error?.localizedDescription ?? "链路中断")")
        listener?.onDisconnected(error?.localizedDescription ?? "车辆蓝牙已断开")
    }
}

extension VehicleBleClient: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        let inventory = (peripheral.services ?? []).map { $0.uuid.uuidString }.joined(separator: ",")
        listener?.onLog("服务发现完成：[\(inventory)]")
        if let error {
            dispatchFailure("服务发现失败：\(error.localizedDescription)")
            return
        }
        let services = peripheral.services ?? []
        // Android picks the Nordic service by UUID and only falls back to the
        // vendor layout. Taking "the first characteristic that can write"
        // instead can land on the wrong service instance: this vehicle exposes
        // both 6E400001 layouts, and only the one Android uses actually has the
        // vehicle listening on its 6E400002.
        var chosen: CBService?
        var txUUID = VehicleBleClient.txNordic
        var rxUUID = VehicleBleClient.rxNordic
        if let nordic = services.first(where: { $0.uuid == VehicleBleClient.serviceNordic }) {
            chosen = nordic
        } else if let vendor = services.first(where: { $0.uuid == VehicleBleClient.serviceNinebot }) {
            chosen = vendor
            txUUID = VehicleBleClient.txNinebot
            rxUUID = VehicleBleClient.rxNinebot
        }
        guard let service = chosen else {
            logGattInventory(peripheral, services)
            dispatchFailure("该设备没有官方 Ninebot GATT 服务；可能是选错 BLE 设备，未发送握手")
            return
        }
        alternateService = services.first { $0.uuid != service.uuid }
        expectedTxUUID = txUUID
        expectedRxUUID = rxUUID
        primaryServiceUUID = service.uuid
        listener?.onLog("匹配 Ninebot service=\(service.uuid.uuidString)，查找 \(txUUID.uuidString) / \(rxUUID.uuidString)")
        peripheral.discoverCharacteristics([txUUID, rxUUID], for: service)
    }

    /// Android `logGattInventory`.
    private func logGattInventory(_ peripheral: CBPeripheral, _ services: [CBService]) {
        for (index, service) in services.enumerated() {
            listener?.onLog("GATT service[\(index + 1)] \(service.uuid.uuidString)")
            for characteristic in service.characteristics ?? [] {
                listener?.onLog("  char \(characteristic.uuid.uuidString) properties=0x\(String(characteristic.properties.rawValue, radix: 16))")
            }
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard self.peripheral === peripheral else { return }
        guard service.uuid == primaryServiceUUID else {
            listener?.onLog("忽略其他服务 \(service.uuid.uuidString)")
            return
        }
        if let error {
            logGattInventory(peripheral, peripheral.services ?? [])
            dispatchFailure("特征发现失败：\(error.localizedDescription)")
            return
        }
        let characteristics = service.characteristics ?? []
        guard let write = characteristics.first(where: { $0.uuid == expectedTxUUID }),
              let notify = characteristics.first(where: { $0.uuid == expectedRxUUID }) else {
            logGattInventory(peripheral, peripheral.services ?? [])
            dispatchFailure("Ninebot GATT 服务存在，但没有预期的写入/通知特征")
            return
        }

        tx = write
        supportsWriteWithResponse = write.properties.contains(.write)
        // Android: PROPERTY_WRITE_NO_RESPONSE present → WRITE_TYPE_NO_RESPONSE.
        writeType = write.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        listener?.onLog("tx properties=0x\(String(write.properties.rawValue, radix: 16)) rx properties=0x\(String(notify.properties.rawValue, radix: 16)) writeType=\(writeType == .withoutResponse ? "noResponse" : "response")")

        // Android subscribes only to RX, but on this vehicle the reply may also
        // surface on another notify characteristic of the same service (both
        // 6E400002 and 6E400003 report notify-capable properties on some
        // firmware). Subscribing to all of them costs nothing and removes a
        // silent-loss path.
        receiveChars = characteristics.filter {
            $0.properties.contains(.notify) || $0.properties.contains(.indicate)
        }
        if !receiveChars.contains(where: { $0 === notify }) { receiveChars.append(notify) }

        let pendingSubscription = receiveChars.filter { !$0.isNotifying }
        for characteristic in pendingSubscription {
            listener?.onLog("订阅通知 \(characteristic.uuid.uuidString)")
            peripheral.setNotifyValue(true, for: characteristic)
        }
        if pendingSubscription.isEmpty {
            listener?.onLog("通知已处于开启状态，直接开始握手")
            startHandshake()
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard self.peripheral === peripheral else { return }
        let detail = error?.localizedDescription ?? "无"
        listener?.onLog("通知状态 \(characteristic.uuid.uuidString) notifying=\(characteristic.isNotifying) err=\(detail)")
        guard receiveChars.contains(where: { $0 === characteristic }) else { return }
        guard characteristic.isNotifying else {
            // Android fails here: without notifications the vehicle can never
            // answer, so failing fast beats waiting for the 0x5B timeout.
            if error != nil { dispatchFailure("启用车辆通知失败：\(detail)") }
            return
        }
        startHandshake()
    }

    /// Runs 0x5B once per connection, retrying like the dashboard client when the
    /// vehicle stays silent (a without-response write can still be dropped).
    private func startHandshake() {
        let token = stateQueue.sync { handshakeToken }
        let shouldStart = stateQueue.sync { () -> Bool in
            guard handshakeStartedToken != token else { return false }
            handshakeStartedToken = token
            return true
        }
        guard shouldStart else {
            listener?.onLog("握手已在本连接中启动，忽略重复回调")
            return
        }

        listener?.onStatus("蓝牙通道已连接，正在识别车辆…")
        do {
            encryption = try NinebotEncryption2(bluetoothName: deviceName)
        } catch {
            dispatchFailure("Encryption2 初始化失败")
            return
        }
        precomm(attempt: 1, token: token)
    }

    private func precomm(attempt: Int, token: Int) {
        let plain: [UInt8] = [0x5A, 0xA5, 0x00, 0x3E, 0x04, 0x5B, 0x00]
        var preview = "未初始化"
        if let encryption, let wire = try? encryption.encryptInitial(plain) {
            preview = wire.map { String(format: "%02x", $0) }.joined()
        }
        listener?.onLog("0x5B PRE_COMM 第 \(attempt) 次 wire=\(preview)")
        precomm { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                return
            case .failure(let error):
                let stillCurrent = self.stateQueue.sync { self.handshakeToken == token }
                var retryable = false
                if case Failure.timeout = error { retryable = true }
                guard stillCurrent else { return }
                guard retryable else {
                    self.dispatchFailure(error.localizedDescription)
                    return
                }
                guard attempt < 2 else {
                    // Both services advertise 6E400001 on this vehicle; if the
                    // preferred one never answers, try the other once before
                    // giving up on the link.
                    self.cbQueue.async {
                        guard self.stateQueue.sync(execute: { self.handshakeToken == token && self.wantsConnection }) else { return }
                        if !self.switchToAlternateService() { self.dispatchFailure(error.localizedDescription) }
                    }
                    return
                }
                self.listener?.onLog("0x5B 无应答，1 秒后重试（\(attempt)/2）")
                self.callbackQueue.asyncAfter(deadline: .now() + 1) {
                    guard self.stateQueue.sync(execute:{ self.handshakeToken == token }) else { return }
                    self.precomm(attempt: attempt + 1, token: token)
                }
            }
        }
    }


    /// Re-points tx/rx at the other 6E400001 service and re-subscribes.
    private func switchToAlternateService() -> Bool {
        guard let peripheral, let alternate = alternateService else { return false }
        let toVendor = alternate.uuid == VehicleBleClient.serviceNinebot
        listener?.onLog("首选服务无应答，改用另一个 6E400001（\(alternate.uuid.uuidString)）重试")
        expectedTxUUID = toVendor ? VehicleBleClient.txNinebot : VehicleBleClient.txNordic
        expectedRxUUID = toVendor ? VehicleBleClient.rxNinebot : VehicleBleClient.rxNordic
        primaryServiceUUID = alternate.uuid
        alternateService = nil
        tx = nil
        receiveChars = []
        stateQueue.sync { handshakeStartedToken = -1 }
        peripheral.discoverCharacteristics([expectedTxUUID, expectedRxUUID], for: alternate)
        return true
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard self.peripheral === peripheral, receiveChars.contains(where: { $0 === characteristic }) else { return }
        guard error == nil, let value = characteristic.value else {
            listener?.onLog("RX 读取失败：\(error?.localizedDescription ?? "无值")")
            return
        }
        let bytes = [UInt8](value)
        let charPrefix = String(characteristic.uuid.uuidString.prefix(8))
        listener?.onLog("RX \(bytes.count)B @\(charPrefix) \(bytes.map { String(format: "%02x", $0) }.joined())")
        stateQueue.async {
            if !self.authenticated {
                self.listener?.onLog("RX通知 \(bytes.count)B @\(charPrefix)")
            }
            let frames = self.parser.append(bytes)
            for frame in frames {
                self.dispatchLocked(frame)
            }
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        writeLock.lock()
        guard pendingWriteType == .withoutResponse else { writeLock.unlock(); return }
        let completion = writeCompletion
        writeCompletion = nil
        pendingWriteType = nil
        writeLock.unlock()
        completion?(nil)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard self.peripheral === peripheral, tx === characteristic else { return }
        writeLock.lock()
        guard pendingWriteType == .withResponse else { writeLock.unlock(); return }
        let completion = writeCompletion
        writeCompletion = nil
        pendingWriteType = nil
        writeLock.unlock()
        completion?(error)
    }
}

/// Bridges the app's MD5 (see `MD5` below) into the TFT begin payload.
private enum MD5Bridge {
    static func hash(_ data: [UInt8]) -> [UInt8] {
        MD5.hash(data)
    }

    static func hex(_ data: [UInt8]) -> String {
        MD5.hash(data).map { String(format: "%02x", $0) }.joined()
    }
}

extension VehicleBleClient {
    func wifiInfo(session: Int) throws -> AccessPoint {
        func read(_ field: HotspotField) throws -> [UInt8] {
            let request = StateRequest(plain: field.request, initial: false,
                                       predicate: field.accepts, timeout: 4, hotspot: field)
            let frame = try field.read(log: { self.listener?.onLog($0) }) {
                try perform(request, session: session)
            }
            return Array(frame.dropFirst(7).prefix(field.size))
        }
        return try AccessPoint(read(.name), read(.password), read(.address))
    }
}

extension VehicleBleClient {
    /// Main-thread callers may use this callback API. Only enumerated read operations are exposed.
    var metricSessionToken: Int { stateQueue.sync { handshakeToken } }

    func readMetric(_ metric: VehicleMetric, session: Int,
                    completion: @escaping (Result<VehicleReading, Error>) -> Void) {
        readMetric(metric, session: session, forWrite: false, completion: completion)
    }

    private func readMetric(_ metric: VehicleMetric, session: Int, forWrite: Bool,
                            retriedTimeout: Bool = false,
                            completion: @escaping (Result<VehicleReading, Error>) -> Void) {
        performRequest(plain: metric.request, initial: false, predicate: metric.accepts,
                       timeout: 4, expectedMetricToken: session, metricWrite: forWrite) { [weak self] result in
            guard let self, self.metricSessionToken == session else {
                completion(.failure(Failure.message("车辆会话已更换")))
                return
            }
            if case .failure(let error) = result,
               case Failure.timeout = error,
               !forWrite, !retriedTimeout, self.isAuthenticated {
                self.listener?.onLog("读取\(metric.title)超时，正在重试一次")
                self.readMetric(metric, session: session, forWrite: false, retriedTimeout: true, completion: completion)
                return
            }
            completion(result.flatMap { frame in
                guard let reading = metric.decode(Array(frame.dropFirst(7).prefix(metric.size))) else {
                    return .failure(Failure.message("读数长度不符"))
                }
                return .success(reading)
            })
        }
    }
}

extension VehicleBleClient {
    private func beginMetricWriteLocked(_ session: Int) throws {
        guard handshakeToken == session, authenticated, !otaInProgress,
              metricWriteSession == nil, pending == nil else {
            throw Failure.message("车辆会话不可用或有其他操作正在处理")
        }
        metricWriteSession = session
    }

    func sendStaticLight(_ side: VehicleLightSide, color: VehicleLightColor, session: Int, operation:FirmwareOperation,
                         completion: @escaping (Result<Void, Error>) -> Void) {
        stateQueue.async {
            do {
                try operation.check()
                try self.beginMetricWriteLocked(session)
                defer { self.metricWriteSession = nil }
                try self.sendEncryptedLocked(color.packet(for: side))
                self.deliver(.success(()), to: completion)
            } catch { self.deliver(.failure(error), to: completion) }
        }
    }

    /// Confirmed UI operation. Requires a fresh unchanged profile and a matching post-write readback.
    func calibrateBattery(from: BatteryProfile, to: BatteryProfile, session: Int, operation:FirmwareOperation,
                          completion: @escaping (Result<VehicleReading, Error>) -> Void) {
        guard from != to else {
            deliver(.failure(Failure.message("配置未变化，未发送")), to: completion)
            return
        }
        stateQueue.async {
            do { try operation.check(); try self.beginMetricWriteLocked(session) }
            catch { self.deliver(.failure(error), to: completion); return }
            let finish: (Result<VehicleReading, Error>) -> Void = { result in
                self.stateQueue.async {
                    if self.metricWriteSession == session { self.metricWriteSession = nil }
                    self.deliver(result, to: completion)
                }
            }
            self.readMetric(.profile, session: session, forWrite: true) { result in
                self.stateQueue.async {
                    do {
                        try operation.check()
                        guard try result.get().raw == Int(from.raw) else {
                            throw Failure.message("车辆档位发生变化，请重新读取；未发送")
                        }
                        guard self.handshakeToken == session, self.authenticated,
                              self.metricWriteSession == session, !self.otaInProgress,
                              self.pending == nil else {
                            throw Failure.message("连接已变化；未发送")
                        }
                        try self.sendEncryptedLocked([0x5a,0xa5,1,0x3e,0x10,2,0,to.raw])
                        self.callbackQueue.asyncAfter(deadline: .now() + 2.4) {
                            self.readMetric(.profile, session: session, forWrite: true) { feedback in
                                finish(feedback.flatMap { reading in
                                    guard reading.raw == Int(to.raw) else {
                                        return .failure(Failure.message("档位回读不一致，请核对车辆，不要重复发送"))
                                    }
                                    return .success(reading)
                                })
                            }
                        }
                    } catch { finish(.failure(error)) }
                }
            }
        }
    }
}

extension VehicleBleClient {
    func runFirmwareTransfer(_ image:Data, board target:FirmwareCatalog.Board, selectedName:String, selectedDigest:String, session:Int,
                         operation:FirmwareOperation, stage:@escaping (String)->Void,
                         progress:@escaping (Int,Int)->Void) throws {
        let board = target == .dis ? NinebotFrames.boardDIS : NinebotFrames.boardTFT
        func validate() throws {
            try operation.check()
            let permitted=stateQueue.sync { authenticated && handshakeToken == session }
            guard permitted else { throw TFTError("认证会话已变更，停止发送") }
        }
        let send:DISRestore.Send = { command,index,data,minimum,timeout in
            try validate()
            return try self.iapRequest(board:board,command:command,index:index,data:data,timeout:timeout,
                                       stage:target.rawValue,minimumAckIndex:minimum)
        }
        let noWait:(UInt8,UInt8,[UInt8]) throws -> Void = { command,index,data in
            try validate()
            try self.sendEncryptedNoWait(NinebotFrames.boardPlainFrame(board:board,command:command,index:index,data:data),wait:5)
        }
        try FirmwareCatalog.verifySelectedRaw(image,name:selectedName,digest:selectedDigest)
        switch target {
        case .dis:
            try DISRestore.runTransport(image,send:send,
                               reboot:{try noWait(NinebotFrames.cmdIAPReset,0,[])},onStage:stage,onProgress:progress)
        case .tft:
            try TFTStockRestore.runTransport(image,send:send,sendNoWait:noWait,pace:{
                Thread.sleep(forTimeInterval:NinebotFrames.tftSmallPacketInterval)
            },onStage:stage,onProgress:progress)
        }
    }
}
