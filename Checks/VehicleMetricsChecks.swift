import Foundation

func runVehicleMetricsChecks() {
    let profile = VehicleMetric.profile
    precondition(profile.request == [0x5a,0xa5,1,0x3e,0x10,1,0,1])
    let good: [UInt8] = [0x5a,0xa5,1,0x10,0x3e,4,0,0x52]
    precondition(profile.accepts(good))
    precondition(!profile.accepts(Array(good.dropLast())))
    precondition(!VehicleMetric.soc.accepts(good))
    precondition(BatteryProfile(raw: 0x52)?.capacity == 24500)
    precondition(BatteryProfile(raw: 0)?.capacity == 20000)
    precondition(BatteryProfile(raw: 0x0f) == nil)
    precondition(BatteryProfile.choices(voltage: 84).isEmpty)
    let nominal = BatteryProfile.voltages.flatMap { BatteryProfile.choices(voltage: $0) }
    precondition(nominal.count == 48 && Set(nominal.map(\.raw)).count == 48)
    for (code, voltage) in BatteryProfile.voltages.enumerated() {
        let rows = BatteryProfile.choices(voltage: voltage)
        precondition(rows.allSatisfy { $0.voltage == voltage && Int($0.raw & 0x0f) == code })
        precondition(rows.map(\.index) == Array(0..<16))
    }
    precondition(BatteryProfile.choices(voltage: 48)[5].capacity == 24500)
    precondition(BatteryProfile.choices(voltage: 60)[5].capacity == 26000)
    print("PASS battery nominal voltage choices, capacities and unique wire profiles")
    precondition(VehicleMetric.soc.decode([101])?.value == nil)
    precondition(VehicleMetric.soc.decode([100])?.value == "100%")
    precondition(VehicleMetric.capacity.decode([0x34,0x12])?.raw == 4660)
    precondition(VehicleMetric.disVoltage.decode([0x03,0x80])?.value == "48 V")
    precondition(VehicleMetric.disVersion.decode([0x34,0x12])?.value == "0x1234")
    var a = VehicleMetricHistory(), b = VehicleMetricHistory()
    a.record(profile.decode([0xff])!, for: profile)
    precondition(a.firstProfile == nil)
    for tick in 0..<21 { a.record(profile.decode([0x52], at: Date(timeIntervalSince1970: Double(tick)))!, for: profile) }
    precondition(a.profiles.count == 20 && a.profiles.first?.timestamp.timeIntervalSince1970 == 1)
    precondition(a.previous[profile]?.timestamp.timeIntervalSince1970 == 19)
    b.record(profile.decode([0])!, for: profile)
    a.clearProfiles()
    precondition(a.profiles.isEmpty && a.firstProfile == 0x52 && b.firstProfile == 0)
    print("Vehicle metrics and profile history checks passed")
}
