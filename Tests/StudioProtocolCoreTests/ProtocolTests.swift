import XCTest
@testable import StudioProtocolCore

final class ProtocolTests: XCTestCase {
    func testStandardDigestVectors() {
        let bytes = Array("abc".utf8)
        XCTAssertEqual(MD5.hash(bytes), NinebotFrames.hex("900150983cd24fb0d6963f7d28e17f72"))
        XCTAssertEqual(SHA1.hash(bytes), NinebotFrames.hex("a9993e364706816aba3e25717850c26c9cd0d89d"))
    }

    func testStandardAESBlock() {
        XCTAssertEqual(AES128.encryptBlock(
            key: NinebotFrames.hex("000102030405060708090a0b0c0d0e0f"),
            block: NinebotFrames.hex("00112233445566778899aabbccddeeff")
        ), NinebotFrames.hex("69c4e0d86a7b0430d8cdb78070b4c55a"))
    }

    func testNotificationFramingWithNoiseAndSplit() {
        let first: [UInt8] = [0x5a, 0xa5, 0] + Array(repeating: 0x17, count: 10)
        let second: [UInt8] = [0x5a, 0xa5, 2] + Array(repeating: 0x39, count: 12)
        var receiver = NinebotFrameBuffer()
        XCTAssertEqual(receiver.append([0xff, 0x00] + Array(first.prefix(5))), [])
        XCTAssertEqual(receiver.pendingByteCount, 5)
        XCTAssertEqual(receiver.append(Array(first.dropFirst(5)) + second), [first, second])
        XCTAssertEqual(receiver.pendingByteCount, 0)
    }

    func testTwoModelsDoNotShareAutomaticFirmwareSelection() {
        let a = "2PDA0000000123"
        XCTAssertTrue(VehicleModelCatalog.isVehicleCandidate(a))
        XCTAssertTrue(VehicleModelCatalog.displayName(a)?.contains(" / ") == true)
        XCTAssertNil(FirmwareLibrary.profile(forSerial: a))
        XCTAssertFalse(VehicleModelCatalog.isVehicleCandidate("NBNavi00000000"))
    }

    func testAllPublishedNonStockVariantDigestsAreDistinctAndInspectOnly() {
        let variants = FirmwareLibrary.inspectionOnlyVariants
        XCTAssertEqual(variants.count, 8)
        XCTAssertEqual(Set(variants.map(\.id)).count, 8)
        for item in variants {
            XCTAssertEqual(item.id.count, 64)
            XCTAssertEqual(FirmwareLibrary.inspectionOnlyVariant(sha256: item.id.uppercased()), item)
        }
        XCTAssertNil(FirmwareLibrary.inspectionOnlyVariant(sha256: FirmwareLibrary.disStockSha256))
    }
}
