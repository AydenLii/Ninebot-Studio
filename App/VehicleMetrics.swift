import Foundation

enum VehicleMetric: String, CaseIterable, Codable, Identifiable {
    case profile, soc, capacity, disVoltage, disVersion
    var id: Self { self }
    var title: String {
        switch self {
        case .profile: return "电池容量档位"
        case .soc: return "剩余电量"
        case .capacity: return "计量模块容量"
        case .disVoltage: return "仪表电压配置"
        case .disVersion: return "DIS 版本原值"
        }
    }
    var board: UInt8 { self == .disVoltage || self == .disVersion ? 0x01 : 0x10 }
    var register: UInt8 {
        switch self {
        case .profile: return 0
        case .soc: return 2
        case .capacity: return 0x1c
        case .disVoltage: return 0x92
        case .disVersion: return 0x3d
        }
    }
    var size: Int { self == .profile || self == .soc ? 1 : 2 }
    var request: [UInt8] { [0x5a,0xa5,1,0x3e,board,1,register,UInt8(size)] }
    func accepts(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 7 + size && bytes[3] == board && bytes[4] == 0x3e &&
            bytes[5] == 4 && bytes[6] == register && Int(bytes[2]) == size
    }
    func decode(_ payload: [UInt8], at date: Date = Date()) -> VehicleReading? {
        guard payload.count == size else { return nil }
        let raw = Int(payload[0]) | (size == 2 ? Int(payload[1]) << 8 : 0)
        var text: String?
        switch self {
        case .profile: text = BatteryProfile(raw: UInt8(raw)).map {
            "\($0.voltage) V · \(String(format: "%.1f", Double($0.capacity) / 1000)) Ah · 档位 \($0.index)"
        }
        case .soc: text = raw <= 100 ? "\(raw)%" : nil
        case .capacity: text = raw > 0 && raw < 65535 ? "\(raw) mAh" : nil
        case .disVoltage:
            let code = (raw & 15) - 1
            text = BatteryProfile.voltages.indices.contains(code) ? "\(BatteryProfile.voltages[code]) V" : nil
        case .disVersion: text = String(format: "0x%04X", raw)
        }
        return VehicleReading(raw: raw, rawHex: payload.map { String(format: "%02X", $0) }.joined(separator: " "),
                              value: text, timestamp: date)
    }
}

struct BatteryProfile: Equatable {
    static let capacities = [20000,10500,18000,36000,10500,26000,14000,38000,13000,22000,39000,45000,46000,55000,52000,18000]
    static let voltages = [72,60,48]
    let raw: UInt8
    var index: Int { Int(raw >> 4) }
    var voltage: Int { Self.voltages[Int(raw & 15)] }
    var capacity: Int { raw == 0x52 ? 24500 : Self.capacities[index] }
    var label: String { "\(voltage) V · \(capacity) mAh" }
    static func choices(voltage:Int) -> [BatteryProfile] {
        guard let code=voltages.firstIndex(of:voltage) else { return [] }
        return capacities.indices.compactMap { BatteryProfile(raw:UInt8(($0 << 4) | code)) }
    }
    init?(raw: UInt8) {
        guard Int(raw & 15) < Self.voltages.count else { return nil }
        self.raw = raw
    }
}

struct VehicleReading: Codable, Equatable {
    let raw: Int
    let rawHex: String
    let value: String?
    let timestamp: Date
}

struct VehicleMetricHistory: Codable {
    private(set) var firstProfile: UInt8?
    private(set) var last: [VehicleMetric: VehicleReading] = [:]
    private(set) var previous: [VehicleMetric: VehicleReading] = [:]
    private(set) var profiles: [VehicleReading] = []
    struct Snapshot: Codable {
        let at: Date
        let profile: VehicleReading?
        let soc: VehicleReading?
        let capacity: VehicleReading?
    }
    private var snapshotsStorage:[Snapshot]?
    var snapshots:[Snapshot] { snapshotsStorage ?? [] }
    mutating func recordSnapshot(_ readings:[VehicleMetric:VehicleReading]) {
        if readings.isEmpty {return}
        let snapshot=Snapshot(at:Date(),profile:readings[.profile],soc:readings[.soc],capacity:readings[.capacity])
        snapshotsStorage=Array(([snapshot]+snapshots).prefix(20))
    }

    mutating func record(_ reading: VehicleReading, for metric: VehicleMetric) {
        previous[metric] = last[metric]
        last[metric] = reading
        guard metric == .profile, let value = UInt8(exactly: reading.raw),
              BatteryProfile(raw: value) != nil, reading.value != nil else { return }
        if firstProfile == nil { firstProfile = value }
        profiles.append(reading)
        if profiles.count > 20 { profiles.removeFirst(profiles.count - 20) }
    }

    mutating func clearProfiles() { profiles.removeAll(); snapshotsStorage=[] }
}

enum VehicleLightSide: String, CaseIterable {
    case left, right
    var register: UInt8 { self == .left ? 142 : 157 }
}

struct VehicleLightColor: Codable, Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let white: UInt8
    func packet(for side: VehicleLightSide) -> [UInt8] {
        [0x5a,0xa5,4,0x3e,1,3,side.register,red,green,blue,white]
    }
}
