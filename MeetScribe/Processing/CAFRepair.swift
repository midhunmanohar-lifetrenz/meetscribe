import Foundation

/// Repairs the header of a .caf file whose writer never closed it (app crash, forced
/// quit, power loss). The audio bytes are all on disk, but the `data` chunk size in the
/// header may still say "unknown" (-1), 0, or a stale value. This rewrites it to match
/// the bytes actually present (rounded down to whole frames).
///
/// CAF layout: 8-byte file header ('caff', version, flags), then chunks of
/// [4-byte type][8-byte big-endian size][payload]. The `data` payload starts with a
/// 4-byte edit count followed by the audio.
enum CAFRepair {
    enum Outcome: Equatable, Sendable {
        case notCAF
        case healthy
        case repaired(oldSize: Int64, newSize: Int64)
        case unrepairable(String)
    }

    @discardableResult
    static func repairIfNeeded(url: URL) throws -> Outcome {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }

        let fileSize = Int64(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        guard fileSize >= 8,
              let header = try handle.read(upToCount: 8), header.count == 8,
              header.prefix(4) == Data("caff".utf8)
        else { return .notCAF }

        var offset: Int64 = 8
        var bytesPerFrame: Int64 = 0

        while offset + 12 <= fileSize {
            try handle.seek(toOffset: UInt64(offset))
            guard let chunkHeader = try handle.read(upToCount: 12), chunkHeader.count == 12 else { break }
            let type = String(decoding: chunkHeader.prefix(4), as: UTF8.self)
            let size = chunkHeader.subdata(in: 4..<12).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            let payloadStart = offset + 12

            if type == "desc" {
                // AudioStreamBasicDescription, big-endian: Float64 rate, then UInt32s;
                // mBytesPerPacket is at payload offset 16.
                try handle.seek(toOffset: UInt64(payloadStart + 16))
                if let bytes = try handle.read(upToCount: 4), bytes.count == 4 {
                    bytesPerFrame = Int64(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
                }
            }

            if type == "data" {
                let available = fileSize - payloadStart  // includes the 4-byte edit count
                guard available >= 4 else { return .unrepairable("data chunk has no payload") }
                var audioBytes = available - 4
                if bytesPerFrame > 0 {
                    audioBytes -= audioBytes % bytesPerFrame
                }
                let correct = audioBytes + 4

                // A closed file has the exact size; an unknown (-1), empty or impossible
                // value means the writer never finished.
                guard size == -1 || size <= 4 || size > available else { return .healthy }

                var bigEndian = correct.bigEndian
                let sizeData = Data(bytes: &bigEndian, count: 8)
                try handle.seek(toOffset: UInt64(offset + 4))
                try handle.write(contentsOf: sizeData)
                // Drop a trailing partial frame so readers do not choke on it.
                let newEnd = payloadStart + correct
                if newEnd < fileSize {
                    try handle.truncate(atOffset: UInt64(newEnd))
                }
                return .repaired(oldSize: size, newSize: correct)
            }

            guard size >= 0 else { return .unrepairable("chunk '\(type)' before data has unknown size") }
            offset = payloadStart + size
        }
        return .unrepairable("no data chunk")
    }
}
