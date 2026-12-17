import Foundation

func firmwareCatalogChecks() {
    let manualPayload = Data(repeating: 0x54,count:256)
    let renamed = try! Inspection.check(manualPayload,name:"manual-image.dat")
    precondition(FirmwareCatalog.canSelectRawTarget(renamed))
    try! FirmwareCatalog.verifySelectedRaw(manualPayload,name:"manual-image.dat",digest:renamed.id)
    var substituted = manualPayload
    substituted[0] = 0
    do {
        try FirmwareCatalog.verifySelectedRaw(substituted,name:"manual-image.dat",digest:renamed.id)
        preconditionFailure("a different file must not silently replace the user's selection")
    } catch FirmwareCatalog.Failure.digestMismatch {} catch { preconditionFailure("unexpected error: \(error)") }
    print("PASS manual firmware transport does not depend on a version, model, catalog or extension")

    let catalog = FirmwareCatalog.entries
    let expected: [Set<String>] = [["0WDA"], ["4LDA","4LDB"], ["1RDA","1RDF"], ["2PDE"], [], ["0WDA"]]
    precondition(catalog.count == expected.count)
    precondition(Set(catalog.map(\.sha256)).count == catalog.count)
    for (index, entry) in catalog.enumerated() {
        let other: FirmwareCatalog.Board = entry.board == .dis ? .tft : .dis
        precondition(entry.sha256.count == 64)
        precondition(entry.prefixes == expected[index])
        precondition(entry.validationOnly == expected[index].isEmpty)
        precondition(entry.source?.absoluteString.contains(FirmwareCatalog.revision) == true)
        precondition(entry.source?.lastPathComponent == entry.file)
        precondition(entry.source?.host == "raw.githubusercontent.com")
        for prefix in ["0WDA","4LDA","4LDB","1RDA","1RDF","2PDE","2PDA","WXYZ"] {
            precondition((FirmwareCatalog.route(digest: entry.sha256, vehiclePrefix: prefix.lowercased(), board: entry.board) == entry) == expected[index].contains(prefix))
            precondition(FirmwareCatalog.route(digest: entry.sha256, vehiclePrefix: prefix, board: other) == nil)
        }
        do {
            try FirmwareCatalog.verifyReference(Data(), entry: entry)
            preconditionFailure("wrong size accepted")
        } catch FirmwareCatalog.Failure.unexpectedLength {} catch { preconditionFailure("wrong error: \(error)") }
        do {
            try FirmwareCatalog.verifyReference(Data(repeating: 0, count: entry.size), entry: entry)
            preconditionFailure("wrong digest accepted")
        } catch FirmwareCatalog.Failure.digestMismatch {} catch { preconditionFailure("wrong error: \(error)") }
    }
    precondition(FirmwareCatalog.route(digest: String(repeating: "0", count: 64), vehiclePrefix: "0WDA", board: .tft) == nil)
    let variants = FirmwareLibrary.inspectionOnlyVariants
    precondition(variants.count == 8 && Set(variants.map(\.id)).count == variants.count)
    for v in variants {
        precondition(FirmwareLibrary.inspectionOnlyVariant(sha256:v.id.uppercased()) == v)
        let file = Inspection(id:v.id,kind:"未知格式或文件不完整",size:v.size,matches:false,name:"imported.bin",date:Date())
        for board in [FirmwareCatalog.Board.dis,.tft] {
            precondition(!FirmwareCatalog.allowsCustom(file,board:board))
            precondition(FirmwareCatalog.route(digest:v.id,vehiclePrefix:"0WDA",board:board) == nil)
        }
    }
    print("Firmware variants: eight upstream digests recognized, all blocked from automatic and custom write routes")
    let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let cache=FirmwareCatalog.ReferenceCache(directory:folder)
    let entry=catalog[0]
    precondition(!cache.contains(entry))
    precondition((try? cache.load(entry)) == nil)
    do {
        try cache.save(Data([1,2,3]),entry:entry)
        preconditionFailure("invalid reference persisted")
    } catch FirmwareCatalog.Failure.unexpectedLength {} catch {preconditionFailure("unexpected error")}
    do {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:folder)}
        let path=folder.appendingPathComponent(entry.sha256+".bin")
        try Data(repeating:0,count:entry.size).write(to:path)
        precondition(cache.contains(entry))
        do { _ = try cache.load(entry); preconditionFailure("invalid digest imported from cache") }
        catch FirmwareCatalog.Failure.digestMismatch {}
        try FileManager.default.removeItem(at:path)
        let different=folder.appendingPathComponent("different.bin")
        try Data(repeating:0,count:entry.size).write(to:different)
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:different)
        do { _ = try cache.load(entry); preconditionFailure("symlink trusted as cache") }
        catch FirmwareCatalog.Failure.unexpectedLength {}
    } catch {preconditionFailure("cache test setup or execution failed: \(error)")}
    print("Firmware cache: invalid writes, corrupted contents, and symbolic links are rejected")
    print("Firmware catalog: six reference records; pinned source, prefix/target routes, length and digest rejection passed")
}
