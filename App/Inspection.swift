import Foundation
import CryptoKit

struct Inspection: Codable, Identifiable {
    let id: String
    let kind: String
    let size: Int
    let matches: Bool
    let name: String
    let date: Date
    var imageEntries: [ImageEntry]? = nil
    var theme: ThemeMetadata? = nil
    struct ImageEntry: Codable, Equatable {
        let name: String
        let compressedSize: Int
        let expandedSize: Int
    }
    struct ThemeMetadata: Codable, Equatable {
        let slug: String
        let title: String
        let crc32: String
        let width: Int
        let height: Int
    }
    static let limit = 32 * 1024 * 1024
    static func check(_ data: Data, name: String) throws -> Self {
        guard !data.isEmpty, data.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
        let hash = SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined()
        let kind: String
        let matches: Bool
        var entries: [ImageEntry]?
        var metadata: ThemeMetadata?
        if data.starts(with:"D2X5".utf8) {
            entries = try imageDirectory(Data(data))
            kind = "D2X5 · ZIP"
            matches = FirmwareLibrary.bundledPackage(digest:hash).map { $0.category != .theme && $0.size == data.count } ?? false
        } else if hash == FirmwareLibrary.stockV607Digest &&
                    FirmwareLibrary.bundledPackage(digest:hash)?.size == data.count {
            // The upstream raw encrypted OTA payload is sent unchanged, identified by its pinned digest.
            kind = "九号原厂 TFT · 加密 OTA"
            matches = true
        } else if data.starts(with:"NTM1".utf8) {
            let pack = try ThemePackage(Data(data))
            metadata = .init(slug: pack.slug, title: pack.title, crc32: String(format: "%08x", UInt32(truncatingIfNeeded: pack.crc)), width: 854, height: 480)
            kind = "NTM1"
            matches = FirmwareLibrary.bundledPackage(digest:hash).map { $0.category == .theme && $0.size == data.count } ?? false
        } else {
            kind = "未知格式或文件不完整"
            matches = false
        }
        return Self(id:hash,kind:kind,size:data.count,matches:matches,name:name,date:Date(),imageEntries:entries,theme:metadata)
    }
    private static func imageDirectory(_ d: Data) throws -> [ImageEntry] {
        let failure = CocoaError(.fileReadCorruptFile)
        guard d.count >= 150, d[128..<132].elementsEqual([80,75,3,4]) else { throw failure }
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i+1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i+2) << 16 }
        guard let e = stride(from: d.count-22, through: max(128, d.count-65557), by: -1).first(where: {
            u32($0) == 0x06054b50 && $0+22+u16($0+20) == d.count
        }) else { throw failure }
        let count = u16(e+10), length = u32(e+12), start = e-length, offset = u32(e+16)
        let base = start-offset
        guard u16(e+4) == 0, u16(e+6) == 0, u16(e+8) == count,
              count > 0, count <= 4096, start >= 128, (base == 0 || base == 128) else { throw failure }
        var p = start, entries: [ImageEntry] = []
        for _ in 0..<count {
            guard p <= e-46, u32(p) == 0x02014b50, u16(p+34) == 0 else { throw failure }
            let nameCount = u16(p+28), extra = u16(p+30), comment = u16(p+32)
            let next = p+46+nameCount+extra+comment
            let packed = u32(p+20), expanded = u32(p+24), local = base+u32(p+42)
            guard nameCount > 0, next <= e, local >= 128, local <= start-30,
                  u32(local) == 0x04034b50, u16(local+26) == nameCount else { throw failure }
            let dataStart = local+30+nameCount+u16(local+28)
            guard dataStart <= start, packed <= start-dataStart,
                  d[(local+30)..<(local+30+nameCount)].elementsEqual(d[(p+46)..<(p+46+nameCount)]),
                  let name = String(data: d[(p+46)..<(p+46+nameCount)], encoding: .utf8),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw failure }
            entries.append(.init(name: name, compressedSize: packed, expandedSize: expanded))
            p = next
        }
        guard p == e else { throw failure }
        return entries
    }
    var title: String { FirmwareLibrary.bundledPackage(digest:id)?.title ?? theme?.title ?? name }
    var wifiWriteRestriction:String? { FirmwareLibrary.wifiWriteRestriction(digest:id) }
    // This route accepts inspected TFT containers; provenance only affects copy.
    var isWiFiTFTPackage:Bool {
        theme == nil && ((kind=="D2X5 · ZIP" && imageEntries != nil) ||
                         (matches && id == FirmwareLibrary.stockV607Digest))
    }
    var wifiFlashWarning:String {
        if id=="61187cdf92924d143caefe75765c594297f892c66281cc9c59ebff5d23452858" {
            return "这是 MIOS 旧版。请确认仪表料号与恢复办法，避免错刷或误降级。"
        }
        return wifiWriteRestriction ?? "未确认这份文件适合当前仪表。请自行核对来源、硬件料号与恢复办法。"
    }
    var categoryName:String {
        if theme != nil {return "仪表主题"}
        if let built=FirmwareLibrary.bundledPackage(digest:id) {
            switch built.category {
            case .release:return "MIOS 发布版"
            case .earlier:return "MIOS 历史版本"
            case .lab:return "小哈电量固件"
            case .recovery:return "九号原厂彩屏恢复包"
            case .theme:return "仪表主题"
            }
        }
        if let ref=FirmwareCatalog.entries.first(where:{$0.id==id}) {
            return ref.board == .dis ? "原厂参考 · 仪表模块" : "原厂参考 · 彩屏"
        }
        if FirmwareLibrary.inspectionOnlyVariant(sha256:id) != nil {return "社区固件 · 只可查看"}
        if kind=="D2X5 · ZIP" {return "彩屏固件 · 未确认车型"}
        return "未识别类型 · 核对来源"
    }
    static func read(_ url:URL) throws -> Self {try check(load(url),name:url.lastPathComponent)}
    static func load(_ url:URL) throws -> Data {
        let grant = url.startAccessingSecurityScopedResource()
        defer { if grant { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var data = Data()
        while data.count <= limit, let part = try file.read(upToCount:262144), !part.isEmpty { data.append(part) }
        guard data.count <= limit else {throw CocoaError(.fileReadTooLarge)}
        return data
    }
}

/// Offline, disk-backed file session. Imported files never trigger device operations.
final class InspectionSession {
    struct Entry: Identifiable {
        let info: Inspection
        let url: URL
        var id: String { info.id }
    }
    private let directory: URL
    private let persistent:Bool
    private(set) var entries: [Entry] = []
    init(persistentDirectory: URL? = nil) throws {
        persistent=persistentDirectory != nil
        directory=persistentDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("ninebot-inspection-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        if persistent {
            for record in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
                where record.pathExtension=="json" {
                guard let attrs=try? record.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      attrs.isRegularFile==true,attrs.isSymbolicLink != true, let size=attrs.fileSize,size<=512*1024,
                      let data=try? Data(contentsOf:record),
                      let info=try? JSONDecoder().decode(Inspection.self,from:data),
                      info.id.count==64,info.id.allSatisfy({"0123456789abcdef".contains($0)}),
                      info.id==record.deletingPathExtension().lastPathComponent,
                      info.size>0,info.size<=Inspection.limit else {continue}
                let url=location(info)
                guard let attrs=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      attrs.isRegularFile==true,attrs.isSymbolicLink != true,attrs.fileSize==info.size else {continue}
                entries.append(.init(info:info,url:url))
            }
            entries.sort{$0.info.date>$1.info.date}
        }
    }
    deinit { if !persistent {try? FileManager.default.removeItem(at:directory)} }

    static func deviceLibrary() throws -> InspectionSession {
        let base=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        let folder=base.appendingPathComponent("NinebotStudio/Packs-v1",isDirectory:true)
        let library=try InspectionSession(persistentDirectory:folder)
        var policy=URLResourceValues();policy.isExcludedFromBackup=true
        var url=folder
        try? url.setResourceValues(policy)
        return library
    }
    private func location(_ info:Inspection)->URL {
        let ext=info.theme != nil ? "ntm" : (info.imageEntries != nil || info.name.lowercased().hasSuffix(".bin") ? "bin" : "data")
        return directory.appendingPathComponent(info.id).appendingPathExtension(ext)
    }
    private func metadata(_ id:String)->URL {
        directory.appendingPathComponent(id).appendingPathExtension("json")
    }

    @discardableResult func add(_ source: URL) throws -> Entry {
        let scope = source.startAccessingSecurityScopedResource()
        defer { if scope { source.stopAccessingSecurityScopedResource() } }
        let staging = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        guard FileManager.default.createFile(atPath: staging.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        var size = 0
        while let chunk = try input.read(upToCount: 262144), !chunk.isEmpty {
            size += chunk.count
            guard size <= Inspection.limit else { throw CocoaError(.fileReadTooLarge) }
            try output.write(contentsOf: chunk)
        }
        try output.close()
        let info = try Inspection.check(Data(contentsOf: staging, options: .mappedIfSafe), name: source.lastPathComponent)
        if let duplicate = entries.first(where: { $0.id == info.id }) { return duplicate }
        guard entries.count < (persistent ? 64 : 10) else { throw TFTError("文件夹放满了，先移除几个不用的文件。") }
        let destination=location(info)
        if persistent,FileManager.default.fileExists(atPath:destination.path) {
            // A prior save may have stopped after placing the data but before the record.
            try FileManager.default.removeItem(at:destination)
        }
        try FileManager.default.moveItem(at:staging,to:destination)
        if persistent {
            do {try JSONEncoder().encode(info).write(to:metadata(info.id),options:.atomic)}
            catch {try? FileManager.default.removeItem(at:destination);throw error}
        }
        let entry=Entry(info:info,url:destination)
        entries.insert(entry,at:0)
        return entry
    }

    func remove(_ id: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        try FileManager.default.removeItem(at:entries[index].url)
        if persistent {try? FileManager.default.removeItem(at:metadata(id))}
        entries.remove(at: index)
    }

    func export(_ id: String, to destination: URL) throws {
        guard let entry = entries.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let scope = destination.startAccessingSecurityScopedResource()
        defer { if scope { destination.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: entry.url, to: destination)
    }
}
