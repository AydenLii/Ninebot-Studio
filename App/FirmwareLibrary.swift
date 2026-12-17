import Foundation

/// 1:1 port of the firmware constants and selection helpers from
/// `VehicleHandshakeActivity` (the Android tool kept them as private static
/// fields; they live here so they can be tested).
public enum FirmwareLibrary {
    // MARK: - Firmware profile names (Android: FIRMWARE_*)

    public static let mzMixV1 = "MZMIX2024"
    public static let mzMixV2 = "未测试固件"
    public static let mz3_30 = "MZ3 30"
    public static let mmax2_110P = "Mmax2 110P"
    public static let mzMix25 = "MZ MIX 25"

    public static let profiles = [mzMixV1, mzMixV2, mz3_30, mmax2_110P, mzMix25]

    // MARK: - Assets and hashes

    public static let disStockAsset = "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin"
    public static let disStockSha256 = "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5"
    public static let disSpeedAsset = "DIS_WMDLB25FKA0960_v601_speed.bin"
    public static let disSpeedSha256 = "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973"
    public static let disUnlockVoltageV1Asset = "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v1_blueEncrypt.bin"
    public static let disUnlockVoltageV1Sha256 = "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260"
    public static let disUnlockVoltageV2Asset = "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v2_index33_blueEncrypt.bin"
    public static let disUnlockVoltageV2Sha256 = "eefcb3c7a4a13f295e041a79b0ff09ac0cc434e37a0f8db7102446c5ae1c74dc"
    public static let disStockVoltageV1Asset = "DIS_WMDLB25FKA0960_v601_time_voltage_v1_blueEncrypt.bin"
    public static let disStockVoltageV1Sha256 = "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a"
    public static let disStockVoltageV2Asset = "DIS_WMDLB25FKA0960_v601_time_voltage_v2_index33_blueEncrypt.bin"
    public static let disStockVoltageV2Sha256 = "9374be930b5c176270a3c2e0001a9fbfe8b1ac5095c890a1db170822beaf23e5"
    public static let disEncryptedSize = 385_024

    public static let mz3OriginalAsset = "MZ3_30_original.bin"
    public static let mz3OriginalSha256 = "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac"
    public static let mz3SpeedAsset = "MZ3_30_speed.bin"
    public static let mz3SpeedSha256 = "120cae28f60ea52fcf0f595800867916f84127822aebfc741eb09438649a6d24"
    public static let mz3EncryptedSize = 418_104

    public static let mmax2StockAsset = "MMAX2_110P_stock.bin"
    public static let mmax2StockSha256 = "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c"
    public static let mmax2SpeedAsset = "MMAX2_110P_speed.bin"
    public static let mmax2SpeedSha256 = "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641"
    public static let mmax2EncryptedSize = 431_312

    public static let mzMix25StockAsset = "MZMIX25_stock.bin"
    public static let mzMix25StockSha256 = "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe"
    public static let mzMix25SpeedAsset = "MZMIX25_speed.bin"
    public static let mzMix25SpeedSha256 = "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc"
    public static let mzMix25EncryptedSize = 412_736

    public static let tftStockAsset = "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin"
    public static let tftStockSha256 = "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa"
    public static let tftEncryptedSize = 1_791_280

    // MARK: - Profile predicates (Android: isMzMixProfile ...)

    public static func isMzMixProfile(_ firmware: String) -> Bool {
        firmware == mzMixV1 || firmware == mzMixV2
    }

    public static func isMz3Profile(_ firmware: String) -> Bool { firmware == mz3_30 }

    public static func isMmax2Profile(_ firmware: String) -> Bool { firmware == mmax2_110P }

    public static func isMzMix25Profile(_ firmware: String) -> Bool { firmware == mzMix25 }

    public static func isThirdPartySpeedProfile(_ firmware: String) -> Bool {
        isMmax2Profile(firmware) || isMzMix25Profile(firmware)
    }

    public static func hasTftFirmware(_ firmware: String) -> Bool { isMzMixProfile(firmware) }

    public static func operationProfileLabel(_ firmware: String) -> String {
        if isMmax2Profile(firmware) { return "Mmax2 110P v6.4.1" }
        if isMzMix25Profile(firmware) { return "MZ MIX 25 v3.1.5" }
        if isMz3Profile(firmware) { return "MZ3 30" }
        return "MZMIX2024"
    }

    // MARK: - Asset selection

    public static func stockAsset(for firmware: String) -> String? {
        if isMz3Profile(firmware) { return mz3OriginalAsset }
        if isMmax2Profile(firmware) { return mmax2StockAsset }
        if isMzMix25Profile(firmware) { return mzMix25StockAsset }
        if isMzMixProfile(firmware) { return disStockAsset }
        return nil
    }

    public static func stockSha256(for firmware: String) -> String? {
        if isMz3Profile(firmware) { return mz3OriginalSha256 }
        if isMmax2Profile(firmware) { return mmax2StockSha256 }
        if isMzMix25Profile(firmware) { return mzMix25StockSha256 }
        if isMzMixProfile(firmware) { return disStockSha256 }
        return nil
    }

    public static func speedAsset(for firmware: String) -> String? {
        if isMz3Profile(firmware) { return mz3SpeedAsset }
        if isMmax2Profile(firmware) { return mmax2SpeedAsset }
        if isMzMix25Profile(firmware) { return mzMix25SpeedAsset }
        if isMzMixProfile(firmware) { return disSpeedAsset }
        return nil
    }

    public static func speedSha256(for firmware: String) -> String? {
        if isMz3Profile(firmware) { return mz3SpeedSha256 }
        if isMmax2Profile(firmware) { return mmax2SpeedSha256 }
        if isMzMix25Profile(firmware) { return mzMix25SpeedSha256 }
        if isMzMixProfile(firmware) { return disSpeedSha256 }
        return nil
    }

    public static func disEncryptedSize(for firmware: String) -> Int? {
        if isMz3Profile(firmware) { return mz3EncryptedSize }
        if isMmax2Profile(firmware) { return mmax2EncryptedSize }
        if isMzMix25Profile(firmware) { return mzMix25EncryptedSize }
        if isMzMixProfile(firmware) { return disEncryptedSize }
        return nil
    }

    /// `voltageAssetForSelection(boolean stock)`: only the two MzMIX profiles
    /// have time/voltage variants; V1 is the "MZMIX2024" profile and V2 the
    /// "未测试固件" profile.
    public static func voltageAsset(for firmware: String, stock: Bool) -> String? {
        switch firmware {
        case mzMixV1: return stock ? disStockVoltageV1Asset : disUnlockVoltageV1Asset
        case mzMixV2: return stock ? disStockVoltageV2Asset : disUnlockVoltageV2Asset
        default: return nil
        }
    }

    public static func voltageSha256(for firmware: String, stock: Bool) -> String? {
        switch firmware {
        case mzMixV1: return stock ? disStockVoltageV1Sha256 : disUnlockVoltageV1Sha256
        case mzMixV2: return stock ? disStockVoltageV2Sha256 : disUnlockVoltageV2Sha256
        default: return nil
        }
    }

    // MARK: - Serial based auto selection (Android: selectFirmwareForVehicle)

    public static func profile(forSerial serial: String?) -> String? {
        guard let serial, serial.count >= 4 else { return nil }
        switch String(serial.prefix(4)).uppercased() {
        case "0WDA": return mzMixV2
        case "4LDA", "4LDB": return mz3_30
        case "2PDE": return mzMix25
        case "1RDA", "1RDF": return mmax2_110P
        default: return nil
        }
    }

    // MARK: - Known hashes (Android: recommendedFirmwareLabel / isRemovedTftFirmware)

    /// Import recognition only. None of these reference variants enables a write route.
    public struct ReferenceVariant: Equatable, Identifiable {
        public let id: String
        public let label: String
        public let size: Int
    }
    public static let inspectionOnlyVariants: [ReferenceVariant] = [
        .init(id: disSpeedSha256, label: "DIS 速度修改版", size: disEncryptedSize),
        .init(id: disUnlockVoltageV1Sha256, label: "DIS 显示修改 · 时间电压 V1", size: disEncryptedSize),
        .init(id: disUnlockVoltageV2Sha256, label: "DIS 显示修改 · 时间电压 V2", size: disEncryptedSize),
        .init(id: disStockVoltageV1Sha256, label: "DIS 时间电压 V1", size: disEncryptedSize),
        .init(id: disStockVoltageV2Sha256, label: "DIS 时间电压 V2", size: disEncryptedSize),
        .init(id: mz3SpeedSha256, label: "Mz3 30 速度修改版", size: mz3EncryptedSize),
        .init(id: mmax2SpeedSha256, label: "MMAX2 110P 速度修改版", size: mmax2EncryptedSize),
        .init(id: mzMix25SpeedSha256, label: "Mz MIX 25 速度修改版", size: mzMix25EncryptedSize),
    ]

    public static func inspectionOnlyVariant(sha256: String) -> ReferenceVariant? {
        inspectionOnlyVariants.first { $0.id == sha256.lowercased() }
    }

    public static func recommendedFirmwareLabel(sha256: String, tft: Bool) -> String? {
        let value = sha256.lowercased()
        if tft {
            return value == tftStockSha256 ? "TFT 原厂 v341" : nil
        }
        switch value {
        case disStockSha256: return "DIS 原厂 v601"
        case disSpeedSha256: return "DIS 速度解锁固件"
        case disStockVoltageV1Sha256: return "DIS 原厂 + 时间电压 V1"
        case disUnlockVoltageV1Sha256: return "DIS 显示解锁 + 时间电压 V1"
        case disStockVoltageV2Sha256: return "DIS 原厂 + 时间电压 V2"
        case disUnlockVoltageV2Sha256: return "DIS 显示解锁 + 时间电压 V2"
        case mmax2StockSha256: return "Mmax2 110P v6.4.1 原厂"
        case mmax2SpeedSha256: return "Mmax2 110P v6.4.1 第三方解速"
        case mzMix25StockSha256: return "MZ MIX 25 v3.1.5 原厂"
        case mzMix25SpeedSha256: return "MZ MIX 25 v3.1.5 第三方解速"
        default: return nil
        }
    }

    public static let removedTftShas: Set<String> = [
        "118da1b5c89878569c3b4229da0189fb0aa76cfa2024732cd48f87e06ab3772b",
        "307c516bbffe4619661948175d943a4b8e32e494b2f229700e60fc4a478266c9",
        "f5c44dda8567b282472304ea97029e3a687de30df9f527a8e92e6b085e040389"
    ]

    public static func isRemovedTftFirmware(sha256: String) -> Bool {
        removedTftShas.contains(sha256.lowercased())
    }

    public static func assetURL(_ name: String, in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: name, withExtension: nil)
    }
}

extension FirmwareLibrary {
    struct BuiltInPackage: Identifiable, Equatable {
        enum Category { case release, earlier, lab, recovery, theme }
        let file: String
        let title: String
        let summary: String
        let size: Int
        let digest: String
        let category: Category
        var id: String { digest }
        var writeRestriction: String? {
            switch category {
            case .release: return "MIOS 作者发布，未确认与当前实车仪表匹配。请先核对硬件料号与恢复办法。"
            case .lab: return "只在模拟器验证过，不建议刷实车。可能导致仪表黑屏或无法启动。"
            case .recovery: return "这是九号原厂 TFT v607。仅用于匹配的仪表，需能连接升级 Wi-Fi；黑屏且无法连接时不是救砖方案。"
            case .theme: return "这是主题文件，请到「主题」页使用。"
            case .earlier: return nil
            }
        }
        func url(in bundle:Bundle = .main)->URL? {
            let name=file as NSString
            return bundle.url(forResource:name.deletingPathExtension,withExtension:name.pathExtension)
        }
    }

    static let stockV607Digest = "3b5a729d2f7977b278bd0588fa9f93934cd593255ccc00df68ff369f127c4034"
    static let bundledPackages: [BuiltInPackage] = [
        .init(file:"MZ3_30_TFT_v607_stock.bin",title:"九号原厂 TFT v607（2.5.15）",
              summary:"原厂彩屏恢复 · 需连上仪表 Wi-Fi",size:4_019_008,digest:stockV607Digest,category:.recovery),
        .init(file:"mios-tft_v1.5.0.bin",title:"MIOS v1.5.0 原版",
              summary:"MIOS 作者发布 · 不含小哈电量",size:4_159_275,
              digest:"a29eb79d56d0de860e9eb9a8d7d64fa762d1ccbc492ba877bde567b9669aa9f4",category:.release),
        .init(file:"mios-tft-v1.4.0.bin",title:"MIOS v1.4.0 原版",
              summary:"MIOS 作者发布 · 不含小哈电量",size:4_156_756,
              digest:"78c58c3a10cf286c3d49083b7c23001dd53adf9a9eb8e3cc0aa4397131fc688a",category:.release),
        .init(file:"mios-tft.bin",title:"MIOS v1.3.0 原版",
              summary:"旧版 MIOS · 不含小哈电量",size:4_157_087,
              digest:"61187cdf92924d143caefe75765c594297f892c66281cc9c59ebff5d23452858",category:.earlier),
        .init(file:"mios-tft-v1.4.0-xiaoha-lab.bin",title:"MIOS v1.4.0 小哈版",
              summary:"小哈电量 · 停车绑定 · 区分实时和历史电量",size:4_182_397,
              digest:"19cca2b4a8e08c864a1d9b46982956bf3e17b4186738600e276379a29614e150",category:.lab),
        .init(file:"eva_system01.ntm",title:"EVA 战术蜂窝",
              summary:"仪表主题 · 不是固件",size:377_384,
              digest:"47f6f244526065359ea5bc022e020a531b33f977c7ac74720f11d3dd20080df0",category:.theme)
    ]

    static func bundledPackage(digest:String) -> BuiltInPackage? {
        bundledPackages.first { $0.digest == digest.lowercased() }
    }

    static func wifiWriteRestriction(digest:String)->String? {
        if let message=bundledPackage(digest:digest)?.writeRestriction {return message}
        if ["dd8460d6fd4b529f1d2b2629f6bd9fa6c40029369a046068d432a0e66b8dbdb0",
            "d5f3483868ef9d266c0c4b97a6110ad3bc22d9c10c2350ffdeb7536e59163cb9"].contains(digest.lowercased()) {
            return "这是较早的小哈仿真包。未验证实车，不建议刷写。"
        }
        return nil
    }
}
