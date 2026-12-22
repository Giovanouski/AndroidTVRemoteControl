
import Foundation

final class FrameDecoder {

    private var buffer = Data()

    private let maximumFrameSize = 64 * 1024
    private let maximumBufferSize = 128 * 1024

    enum FrameError: Error {
        case bufferLimitExceeded
        case invalidLength
        case frameTooLarge
    }

    func append(_ data: Data) throws -> [Data] {

        guard data.count <= maximumBufferSize - buffer.count else {
            throw FrameError.bufferLimitExceeded
        }

        buffer.append(data)

        var frames: [Data] = []

        while !buffer.isEmpty {

            let prefix = Array(buffer.prefix(5))

            guard let length = Decoder.decodeVarint(prefix) else {

                if prefix.count >= 5 {
                    throw FrameError.invalidLength
                }

                break
            }

            guard length.value > 0 else {
                throw FrameError.invalidLength
            }

            guard length.value <= UInt(maximumFrameSize) else {
                throw FrameError.frameTooLarge
            }

            let totalLength =
                length.bytesCount + Int(length.value)

            guard buffer.count >= totalLength else {
                break
            }

            let frame = Data(buffer.prefix(totalLength))

            frames.append(frame)

            buffer = Data(buffer.dropFirst(totalLength))
        }

        return frames
    }

    var hasPendingData: Bool {
        return !buffer.isEmpty
    }

    func reset() {
        buffer.removeAll()
    }
}
