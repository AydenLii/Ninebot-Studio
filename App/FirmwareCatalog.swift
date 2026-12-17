import Foundation
import CryptoKit

/// Reference digests from the web catalog, not vendor signatures.
enum FirmwareCatalog {
    enum Board: String, Codable { case dis = "DIS", tft = "TFT" }
    struct Entry: Identifiable, Equatable {
        let file: String
        let sha256: String
        let size: Int
        let label: String
        let board: Board
        let prefixes: Set<String>
        var id: String { sha256 }
        var validationOnly: Bool { prefixes.isEmpty }
        func bundledURL(in bundle:Bundle = .main)->URL? {
            let name=file as NSString
            return bundle.url(forResource:name.deletingPathExtension,withExtension:name.pathExtension)
        }
        var source: URL? { FirmwareCatalog.entries.contains(self) ? FirmwareCatalog.sourceRoot.appendingPathComponent(file) : nil }
    }
    static let revision = "1f6d60703d94b2a949019ea2cb14d70b1408a957"
    static let sourceRoot = URL(string: "https://raw.githubusercontent.com/EVWD1337/NinebotDebug/\(revision)/app/src/main/assets/")!
    static let entries: [Entry] = [
        .init(file: "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin", sha256: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5", size: 385024, label: "DIS 原厂 v601", board: .dis, prefixes: ["0WDA"]),
        .init(file: "MZ3_30_original.bin", sha256: "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac", size: 418104, label: "MZ3 30 v2.37.8412 原厂", board: .dis, prefixes: ["4LDA", "4LDB"]),
        .init(file: "MMAX2_110P_stock.bin", sha256: "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c", size: 431312, label: "Mmax2 110P v6.4.1 原厂", board: .dis, prefixes: ["1RDA", "1RDF"]),
        .init(file: "MZMIX25_stock.bin", sha256: "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe", size: 412736, label: "MZ MIX 25 v3.1.5 原厂", board: .dis, prefixes: ["2PDE"]),
        .init(file: "F2Z_DIS_v865_stock.bin", sha256: "67550fb0783ce6d202b0437d656d4a0c5049b34d567785166303061c66bea9d4", size: 412840, label: "F2z 110 v865 · 原标注冲突", board: .dis, prefixes: []),
        .init(file: "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin", sha256: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa", size: 1791280, label: "TFT 原厂 v341", board: .tft, prefixes: ["0WDA"]),
    ]

    enum Failure: LocalizedError {
        case invalidSource, incompatible, unexpectedLength, digestMismatch
        var errorDescription: String? {
            switch self {
            case .invalidSource: return "不是目录中固定版本的固件来源"
            case .incompatible: return "车型或固件目标不匹配；此包不允许恢复写入"
            case .unexpectedLength: return "固件长度不符"
            case .digestMismatch: return "SHA-256 不符"
            }
        }
    }

    static func route(digest: String, vehiclePrefix: String, board: Board) -> Entry? {
        guard vehiclePrefix.utf8.count == 4 else { return nil }
        return entries.first { $0.sha256 == digest.lowercased() && $0.board == board && $0.prefixes.contains(vehiclePrefix.uppercased()) }
    }

    static func verifyReference(_ bytes: Data, entry: Entry) throws {
        guard entries.contains(entry) else { throw Failure.invalidSource }
        guard bytes.count == entry.size else { throw Failure.unexpectedLength }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard hash == entry.sha256 else { throw Failure.digestMismatch }
    }

    static func verifiedRestore(_ bytes: Data, entry: Entry, vehiclePrefix: String, board: Board) throws -> Entry {
        guard route(digest: entry.sha256, vehiclePrefix: vehiclePrefix, board: board) == entry else { throw Failure.incompatible }
        try verifyReference(bytes, entry: entry)
        return entry
    }

    // Only distinguish transport formats and preserve the exact file the user selected.
    // Reference digests, filename and vehicle model are advisory for manual transfers.
    static func canSelectRawTarget(_ info:Inspection) -> Bool {
        info.size >= 256 && info.size <= 32 * 1024 * 1024 &&
        info.theme == nil && info.imageEntries == nil && !info.isWiFiTFTPackage
    }

    static func verifySelectedRaw(_ bytes:Data,name:String,digest:String) throws {
        let info=try Inspection.check(bytes,name:name)
        guard info.id == digest else { throw Failure.digestMismatch }
        guard canSelectRawTarget(info) else { throw Failure.incompatible }
    }

    static func allowsCustom(_ info:Inspection, board:Board) -> Bool {
        guard info.name.lowercased().hasSuffix(".bin"),info.size>=256,
              info.theme==nil,!entries.contains(where:{$0.sha256==info.id}),
              !FirmwareLibrary.isRemovedTftFirmware(sha256:info.id),info.wifiWriteRestriction==nil else {return false}
        // Known variants can be identified offline, never routed as unknown files.
        if FirmwareLibrary.inspectionOnlyVariant(sha256:info.id) != nil { return false }
        if FirmwareLibrary.recommendedFirmwareLabel(sha256:info.id,tft:false) != nil {return false}
        if info.imageEntries != nil { return board == .tft }
        return info.kind=="未知格式或文件不完整"
    }

    static func verifyCustomRaw(_ bytes:Data,name:String,digest:String,board:Board) throws {
        let info=try Inspection.check(bytes,name:name)
        guard allowsCustom(info,board:board),info.id==digest,info.imageEntries==nil else {
            throw Failure.incompatible
        }
    }

    /// Download-on-demand substitute for bundling third-party firmware.
    /// Cache contents never authorize a vehicle write and are verified on every load.
    struct ReferenceCache {
        let directory: URL

        static var local: Self {
            Self(directory: FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
                .appendingPathComponent("NinebotStudio/ReferenceFirmware-v1",isDirectory:true))
        }

        func contains(_ entry:Entry) -> Bool {
            FirmwareCatalog.entries.contains(entry)
                && FileManager.default.fileExists(atPath:path(entry).path)
        }

        func load(_ entry:Entry) throws -> Data? {
            guard FirmwareCatalog.entries.contains(entry) else { throw Failure.invalidSource }
            let url=path(entry)
            guard FileManager.default.fileExists(atPath:url.path) else { return nil }
            let attrs=try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
            guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,attrs.fileSize==entry.size else {
                throw Failure.unexpectedLength
            }
            let data=try Data(contentsOf:url)
            try FirmwareCatalog.verifyReference(data,entry:entry)
            return data
        }

        func save(_ data:Data,entry:Entry) throws {
            try FirmwareCatalog.verifyReference(data,entry:entry)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try data.write(to:path(entry),options:.atomic)
        }

        private func path(_ entry:Entry) -> URL {
            directory.appendingPathComponent(entry.sha256+".bin",isDirectory:false)
        }
    }

    /// Does not interact with a vehicle. No redirects, cookies or credential storage.
    static func download(_ entry: Entry) async throws -> Data {
        guard let url = entry.source else { throw Failure.invalidSource }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else { throw Failure.invalidSource }
        guard response.expectedContentLength < 0 || response.expectedContentLength == Int64(entry.size) else { throw Failure.unexpectedLength }
        var bytes = Data(capacity: entry.size)
        for try await byte in stream {
            guard bytes.count < entry.size else { throw Failure.unexpectedLength }
            bytes.append(byte)
        }
        try verifyReference(bytes, entry: entry)
        return bytes
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
