import Foundation

func checkFileInspection(image: URL, theme: URL) throws {
    func require(_ success: Bool) throws {
        if !success { throw NSError(domain: "FileInspectionCheck", code: 1) }
    }
    func shouldReject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        try require(false)
    }
    let imageData = try Data(contentsOf: image)
    let original = try Inspection.check(imageData, name: "firmware.bin")
    try require(original.matches && original.imageEntries?.count == 8)
    try shouldReject { _ = try Inspection.check(Data(imageData.dropLast()), name: "bad.bin") }
    var forged = imageData
    forged[forged.count-10] = 255
    forged[forged.count-9] = 255
    try shouldReject { _ = try Inspection.check(forged, name: "bad.bin") }
    let themeData = try Data(contentsOf: theme)
    let inspectedTheme = try Inspection.check(themeData, name: "theme.ntm")
    try require(inspectedTheme.matches && inspectedTheme.theme?.width == 854 && inspectedTheme.imageEntries == nil)
    var invalid = themeData
    invalid[invalid.count-1] ^= 1
    try shouldReject { _ = try Inspection.check(invalid, name: "bad.ntm") }
    let encoded = try JSONEncoder().encode(original)
    var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    legacy.removeValue(forKey: "imageEntries")
    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
    let decoded = try JSONDecoder().decode(Inspection.self, from: legacyData)
    try require(decoded.id == original.id && decoded.imageEntries == nil)
    let session = try InspectionSession()
    let a = try session.add(theme)
    let b = try session.add(theme)
    try require(a.id == b.id && session.entries.count == 1)
    let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: destination) }
    try session.export(a.id, to: destination)
    let exported = try Data(contentsOf: destination)
    try require(exported == themeData)
    try session.remove(a.id)
    try require(session.entries.isEmpty && !FileManager.default.fileExists(atPath: a.url.path))

    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    for i in 0..<11 {
        let url = scratch.appendingPathComponent("\(i).bin")
        try Data([UInt8(i)]).write(to: url)
        if i < 10 { _ = try session.add(url) }
        else { try shouldReject { _ = try session.add(url) } }
    }
    try require(session.entries.count == 10)
    let oversized = scratch.appendingPathComponent("oversized.bin")
    try Data([0]).write(to: oversized)
    let oversizedHandle = try FileHandle(forWritingTo: oversized)
    try oversizedHandle.truncate(atOffset: UInt64(Inspection.limit + 1))
    try oversizedHandle.close()
    try shouldReject { _ = try session.add(oversized) }
}

func checkBundledPacksAndLocalLibrary() throws {
    let resources=URL(fileURLWithPath:"Resources",isDirectory:true)
    let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    defer {try? FileManager.default.removeItem(at:folder)}
    let library=folder.appendingPathComponent("file-library")
    let saved=try InspectionSession(persistentDirectory:library)
    for item in FirmwareLibrary.bundledPackages {
        let url=resources.appendingPathComponent(item.file)
        let bytes=try Data(contentsOf:url)
        let info=try Inspection.check(bytes,name:"renamed.data")
        precondition(info.id==item.id && info.matches && info.size==item.size && info.title==item.title)
        precondition(info.isWiFiTFTPackage == (item.category != .theme))
        if item.category == .lab {precondition(info.wifiFlashWarning.contains("只在模拟器"))}
        if item.category == .lab || item.category == .release {
            precondition(info.wifiWriteRestriction != nil)
            let renamed=try Inspection.check(bytes,name:"ordinary.bin")
            precondition(!FirmwareCatalog.allowsCustom(renamed,board:.tft))
            precondition(!FirmwareCatalog.allowsCustom(renamed,board:.dis))
        }
        if item.category == .earlier {precondition(info.wifiWriteRestriction==nil)}
        if item.category == .recovery {
            precondition(!FirmwareCatalog.canSelectRawTarget(info))
            var changed=bytes; changed[changed.count-1] ^= 1
            let unrelated=try Inspection.check(changed,name:item.file)
            precondition(!unrelated.isWiFiTFTPackage && !unrelated.matches)
        }
    }
    for item in FirmwareCatalog.entries {
        try FirmwareCatalog.verifyReference(Data(contentsOf:resources.appendingPathComponent(item.file)),entry:item)
    }

    let new=FirmwareLibrary.bundledPackages.first{$0.category == .lab}!
    let source=resources.appendingPathComponent(new.file)
    let local=folder.appendingPathComponent("renamed without extension")
    try FileManager.default.copyItem(at:source,to:local)
    let first=try saved.add(local)
    let another=try saved.add(source)
    precondition(first.id==another.id && saved.entries.count==1)
    precondition(first.info.wifiWriteRestriction != nil && first.url.pathExtension=="bin")
    let arbitrary=folder.appendingPathComponent("notes.txt")
    try Data("Local document".utf8).write(to:arbitrary)
    let doc=try saved.add(arbitrary)
    precondition(!doc.info.isWiFiTFTPackage && doc.info.theme==nil && !FirmwareCatalog.allowsCustom(doc.info,board:.tft))
    let reopened=try InspectionSession(persistentDirectory:library)
    precondition(reopened.entries.count==2)
    let persisted=reopened.entries.first{$0.id==first.id}
    precondition(persisted?.info.name==local.lastPathComponent && persisted?.info.wifiWriteRestriction != nil)
    try reopened.remove(first.id)
    let after=try InspectionSession(persistentDirectory:library)
    precondition(after.entries.map(\.id)==[doc.id] && FileManager.default.fileExists(atPath:local.path))
    print("PASS bundled package sizes, SHA-256, six reference files, renamed lab keeps Wi-Fi route and warning and persistent local files")
}
