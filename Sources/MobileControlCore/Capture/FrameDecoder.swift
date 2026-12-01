import Foundation
import MobileControlKit

/// Splits a frames connection's bytes into frames: a FrameEvent line, then
/// the header's count of JPEG bytes. Each frame's bytes are copied once, into
/// a buffer of their size, however the network splits them.
struct FrameDecoder {
    enum Item: Equatable {
        case frame(FrameHeader, Data)
        /// The error the runner ended the stream with.
        case failed(String)
    }

    /// The longest header line. A longer line means the stream is out of step.
    static let lineLimit = 4096

    private var line = Data()
    private var header: FrameHeader?
    private var payload = Data()

    /// The frames and errors that chunk completes.
    mutating func feed(_ chunk: Data) throws -> [Item] {
        var items: [Item] = []
        var index = chunk.startIndex
        while index < chunk.endIndex {
            if let header {
                let take = min(header.byteCount - payload.count, chunk.endIndex - index)
                payload.append(chunk[index..<index + take])
                index += take
                if payload.count == header.byteCount {
                    items.append(.frame(header, payload))
                    self.header = nil
                    payload = Data()
                }
                continue
            }
            guard let newline = chunk[index...].firstIndex(of: 0x0A) else {
                line.append(chunk[index...])
                if line.count > Self.lineLimit { throw MobileControlError.message("a frame header ran too long") }
                break
            }
            line.append(chunk[index..<newline])
            index = newline + 1
            let event: FrameEvent
            do {
                event = try JSONDecoder().decode(FrameEvent.self, from: line)
            } catch {
                throw MobileControlError.message(
                    "cannot read a frame header: \(String(decoding: line.prefix(200), as: UTF8.self))")
            }
            line = Data()
            if let error = event.error { items.append(.failed(error)) }
            if let frame = event.frame {
                header = frame
                payload = Data(capacity: frame.byteCount)
                if frame.byteCount == 0 {
                    items.append(.frame(frame, Data()))
                    header = nil
                }
            }
        }
        return items
    }
}
