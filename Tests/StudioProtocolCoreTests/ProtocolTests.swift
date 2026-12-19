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

final class HotspotTests: XCTestCase {
    func testReadFramesAndLateReplies() {
        for (field, reg, size) in [(HotspotField.name, 0xe3, 16), (.password, 0xeb, 8), (.address, 0xef, 4)] {
            XCTAssertEqual(field.request, [0x5a, 0xa5, 1, 0x3e, 0x23, 1, UInt8(reg), UInt8(size)])
            let reply: [UInt8] = [0x5a, 0xa5, UInt8(size), 0x23, 0x3e, 4, UInt8(reg)] + Array(repeating: 1, count: size)
            XCTAssertTrue(field.accepts(reply))
            for other in [HotspotField.name, .password, .address] where other != field {
                XCTAssertFalse(other.accepts(reply))
            }
        }
    }

    func testDelayedReply() throws {
        var count = 0
        let result = try HotspotField.name.read(log: { _ in }) {
            count += 1
            if count == 1 { throw HotspotField.ReplyTimeout(field: .name) }
            return [42]
        }
        XCTAssertEqual(result, [42])
        XCTAssertEqual(count, 2)
    }

    func testBoundedRetryAndSessionChange() {
        var count = 0
        XCTAssertThrowsError(try HotspotField.name.read(log: { _ in }) {
            count += 1
            throw HotspotField.ReplyTimeout(field: .name)
        })
        XCTAssertEqual(count, 2)
        count = 0
        XCTAssertThrowsError(try HotspotField.password.read(log: { _ in }) {
            count += 1
            throw CancellationError()
        })
        XCTAssertEqual(count, 1)
    }

    func testBleWriteChunksRespects20ByteCap() {
        let frame = Array(UInt8(0)..<UInt8(27))
        XCTAssertEqual(
            NinebotFrames.bleWriteChunks(frame, maximumLength: 244).map(\.count),
            [20, 7]
        )
        XCTAssertEqual(
            NinebotFrames.bleWriteChunks(frame, maximumLength: 16).map(\.count),
            [16, 11]
        )
        XCTAssertEqual(
            NinebotFrames.bleWriteChunks(Array(frame.prefix(13)), maximumLength: 244).map(\.count),
            [13]
        )
        XCTAssertEqual(
            NinebotFrames.bleWriteChunks(frame, maximumLength: 0).count,
            27
        )
        XCTAssertTrue(NinebotFrames.bleWriteChunks([], maximumLength: 20).isEmpty)
    }

    func testAuthAttemptPlan() {
        let dual = NinebotFrames.authAttempts(defaultWithoutResponse: true, supportsWithResponse: true)
        XCTAssertEqual(dual.map(\.useWithResponse), [false, false, true])
        XCTAssertEqual(dual.map(\.timeout), [3, 3, 3])

        let noRespOnly = NinebotFrames.authAttempts(defaultWithoutResponse: true, supportsWithResponse: false)
        XCTAssertEqual(noRespOnly.map(\.useWithResponse), [false, false])

        let respOnly = NinebotFrames.authAttempts(defaultWithoutResponse: false, supportsWithResponse: true)
        XCTAssertEqual(respOnly.map(\.useWithResponse), [true, true])
    }
}
