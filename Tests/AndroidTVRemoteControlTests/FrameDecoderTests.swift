
import Foundation
import XCTest

@testable import AndroidTVRemoteControl

final class FrameDecoderTests: XCTestCase {

    private var decoder = FrameDecoder()

    override func setUp() {
        super.setUp()
        decoder = FrameDecoder()
    }

    // MARK: - Complete messages

    func testCompleteFrame() throws {
        let frame = Data([3, 10, 20, 30])

        let result = try decoder.append(frame)

        XCTAssertEqual(result, [frame])
        XCTAssertFalse(decoder.hasPendingData)
    }

    // MARK: - Fragmentation

    func testFragmentedFrame() throws {
        let first = try decoder.append(Data([3, 10]))

        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(decoder.hasPendingData)

        let second = try decoder.append(Data([20, 30]))

        XCTAssertEqual(second, [Data([3, 10, 20, 30])])
        XCTAssertFalse(decoder.hasPendingData)
    }

    func testMultipleFrames() throws {
        let first = Data([2, 10, 20])
        let second = Data([3, 30, 40, 50])

        let result = try decoder.append(first + second)

        XCTAssertEqual(result, [first, second])
        XCTAssertFalse(decoder.hasPendingData)
    }

    func testCompleteAndPartialFrame() throws {
        let first = try decoder.append(
            Data([2, 10, 20, 3, 30])
        )

        XCTAssertEqual(first, [Data([2, 10, 20])])
        XCTAssertTrue(decoder.hasPendingData)

        let second = try decoder.append(Data([40, 50]))

        XCTAssertEqual(second, [Data([3, 30, 40, 50])])
        XCTAssertFalse(decoder.hasPendingData)
    }

    func testFragmentedVarint() throws {
        let payload = Data(repeating: 42, count: 128)

        let first = try decoder.append(Data([0x80]))

        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(decoder.hasPendingData)

        let second = try decoder.append(
            Data([0x01]) + payload
        )

        XCTAssertEqual(
            second,
            [Data([0x80, 0x01]) + payload]
        )

        XCTAssertFalse(decoder.hasPendingData)
    }

    // MARK: - Invalid messages

    func testZeroLength() {
        XCTAssertThrowsError(
            try decoder.append(Data([0x00]))
        ) { error in
            XCTAssertEqual(
                error as? FrameDecoder.FrameError,
                .invalidLength
            )
        }
    }

    func testInvalidVarint() {
        XCTAssertThrowsError(
            try decoder.append(
                Data([0x80, 0x80, 0x80, 0x80, 0x80])
            )
        ) { error in
            XCTAssertEqual(
                error as? FrameDecoder.FrameError,
                .invalidLength
            )
        }
    }

    func testFrameTooLarge() {
        let length = Encoder.encodeVarint(65537)

        XCTAssertThrowsError(
            try decoder.append(Data(length))
        ) { error in
            XCTAssertEqual(
                error as? FrameDecoder.FrameError,
                .frameTooLarge
            )
        }
    }

    func testBufferLimit() {
        let oversizedData = Data(
            repeating: 0xFF,
            count: 128 * 1024 + 1
        )

        XCTAssertThrowsError(
            try decoder.append(oversizedData)
        ) { error in
            XCTAssertEqual(
                error as? FrameDecoder.FrameError,
                .bufferLimitExceeded
            )
        }
    }

    // MARK: - Reset

    func testReset() throws {
        _ = try decoder.append(Data([3, 10]))

        XCTAssertTrue(decoder.hasPendingData)

        decoder.reset()

        XCTAssertFalse(decoder.hasPendingData)

        let frame = Data([2, 40, 50])

        XCTAssertEqual(
            try decoder.append(frame),
            [frame]
        )
    }

    func testEmptyInput() throws {
        let result = try decoder.append(Data())

        XCTAssertTrue(result.isEmpty)
        XCTAssertFalse(decoder.hasPendingData)
    }

    // MARK: - Varint decoder

    func testIncompleteVarint() {
        XCTAssertNil(
            Decoder.decodeVarint([0x80])
        )
    }

    func testValidVarint() {
        let result = Decoder.decodeVarint([0x80, 0x01])

        XCTAssertEqual(result?.value, 128)
        XCTAssertEqual(result?.bytesCount, 2)
    }
}
