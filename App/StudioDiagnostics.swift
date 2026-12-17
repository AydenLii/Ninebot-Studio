import Foundation

enum StudioDiagnostics {
    static func checks() -> [(String,Bool)] {
        let key: [UInt8] = Array(0...15)
        let block: [UInt8] = [0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff]
        let plain: [UInt8] = [0x5a,0xa5,1,0x3e,4,91,0,0]
        let wire = try? NinebotEncryption2(bluetoothName:"N4BCD21A0B123456").encryptInitial(plain)
        let firstMask: [UInt8] = [0x34,0x94,0xa3,0xb7,0x8a]
        let frameOK = wire.map { zip($0.dropFirst(3).prefix(5),plain.dropFirst(3)).map { $0 ^ $1 } == firstMask } ?? false
        return [
            ("AES-128 标准向量", hex(AES128.encryptBlock(key:key,block:block)) == "69c4e0d86a7b0430d8cdb78070b4c55a"),
            ("初始握手向量",frameOK),
            ("电量读取帧",hex(VehicleMetric.soc.request) == "5aa5013e10010201"),
            ("车型识别",VehicleModelCatalog.isKnownSerial("2PDE0000000000") && VehicleModelCatalog.isKnownSerial("2PDE00000000000") && !VehicleModelCatalog.isKnownSerial("ZZZZ0000000000")),
            ("容量档位解析",BatteryProfile(raw:0x52)?.capacity == 24500 && BatteryProfile(raw:0)?.capacity == 20000),
            ("灯条颜色编码",VehicleLightColor(red:255,green:153,blue:0,white:0).packet(for:.left).suffix(5).elementsEqual([142,255,153,0,0]) && lightWhite(255,255,255) == 255 && lightWhite(255,153,0) == 0)
        ]
    }

    static func lightWhite(_ r:UInt8,_ g:UInt8,_ b:UInt8) -> UInt8 {
        r == 255 && g == 255 && b == 255 ? 255 : 0
    }
    private static func hex(_ value:[UInt8]) -> String { value.map{String(format:"%02x",$0)}.joined() }

    static func redact(_ text:String, serial:String? = nil, password:String? = nil, ssid:String? = nil) -> String {
        var safe = text
        for value in [serial,password,ssid].compactMap({$0}) where !value.isEmpty {
            safe = safe.replacingOccurrences(of:value,with:"[已隐藏]",options:.caseInsensitive)
        }
        safe = safe.replacingOccurrences(of:"(?i)(?<![a-z0-9])[a-z0-9]{12,}(?![a-z0-9])",with:"[已隐藏]",options:.regularExpression)
        return safe.replacingOccurrences(of:"(?i)(?:[0-9a-f]{2}[: -]){15,}[0-9a-f]{2}",with:"[已隐藏]",options:.regularExpression)
    }
}
