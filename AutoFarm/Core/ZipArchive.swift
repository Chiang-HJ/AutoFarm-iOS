import Foundation
import zlib

public struct ZipEntryItem {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

/// Shared zero-dependency PKZIP reader & writer with strict decompressed size bounds and CRC32 verification.
public enum ZipArchive {
    private static let maxEntryBytes = 50_000_000
    private static let maxTotalDecompressedBytes = 100_000_000

    public static func createZip(entries: [ZipEntryItem]) -> Data {
        var body = Data()
        var centralDirectory = Data()

        let nowComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let yr = max((nowComponents.year ?? 2026) - 1980, 0)
        let dosTime: UInt16 = UInt16(((nowComponents.hour ?? 12) << 11) | ((nowComponents.minute ?? 0) << 5) | ((nowComponents.second ?? 0) >> 1))
        let dosDate: UInt16 = UInt16((yr << 9) | ((nowComponents.month ?? 1) << 5) | (nowComponents.day ?? 1))

        var writtenCount = 0
        for entry in entries {
            guard let nameBytes = entry.name.data(using: .utf8),
                  nameBytes.count <= Int(UInt16.max),
                  entry.data.count <= Int(UInt32.max),
                  body.count <= Int(UInt32.max),
                  writtenCount < Int(UInt16.max) else {
                continue
            }

            let offset = UInt32(body.count)
            let nameLength = UInt16(nameBytes.count)
            let uncompSize = UInt32(entry.data.count)

            let crc: UInt32 = entry.data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return 0 }
                return UInt32(crc32(0, base, uInt(entry.data.count)))
            }

            // 1. Local File Header
            var local = Data()
            local.append(contentsOf: [0x50, 0x4b, 0x03, 0x04])
            appendLE(UInt16(20), to: &local)
            appendLE(UInt16(0), to: &local)
            appendLE(UInt16(0), to: &local) // Store
            appendLE(dosTime, to: &local)
            appendLE(dosDate, to: &local)
            appendLE(crc, to: &local)
            appendLE(uncompSize, to: &local)
            appendLE(uncompSize, to: &local)
            appendLE(nameLength, to: &local)
            appendLE(UInt16(0), to: &local)
            local.append(nameBytes)

            body.append(local)
            body.append(entry.data)

            // 2. Central Directory Header
            var cd = Data()
            cd.append(contentsOf: [0x50, 0x4b, 0x01, 0x02])
            appendLE(UInt16(20), to: &cd)
            appendLE(UInt16(20), to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(dosTime, to: &cd)
            appendLE(dosDate, to: &cd)
            appendLE(crc, to: &cd)
            appendLE(uncompSize, to: &cd)
            appendLE(uncompSize, to: &cd)
            appendLE(nameLength, to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(UInt16(0), to: &cd)
            appendLE(UInt32(0), to: &cd)
            appendLE(offset, to: &cd)
            cd.append(nameBytes)

            centralDirectory.append(cd)
            writtenCount += 1
        }

        let cdOffset = UInt32(min(body.count, Int(UInt32.max)))
        let cdSize = UInt32(min(centralDirectory.count, Int(UInt32.max)))
        let entryCount = UInt16(writtenCount)

        // 3. End of Central Directory (EOCD)
        var eocd = Data()
        eocd.append(contentsOf: [0x50, 0x4b, 0x05, 0x06])
        appendLE(UInt16(0), to: &eocd)
        appendLE(UInt16(0), to: &eocd)
        appendLE(entryCount, to: &eocd)
        appendLE(entryCount, to: &eocd)
        appendLE(cdSize, to: &eocd)
        appendLE(cdOffset, to: &eocd)
        appendLE(UInt16(0), to: &eocd)

        var res = Data()
        res.reserveCapacity(body.count + centralDirectory.count + eocd.count)
        res.append(body)
        res.append(centralDirectory)
        res.append(eocd)
        return res
    }

    public static func extractEntries(from data: Data) -> [String: Data]? {
        let count = data.count
        guard count >= 22 else { return nil }

        func readUInt16LE(_ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        func readUInt32LE(_ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        let minOffset = max(0, count - 65557)
        var eocdOffset: Int? = nil
        var i = count - 22
        while i >= minOffset {
            if data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(i + 20))
                if i + 22 + commentLen <= count {
                    eocdOffset = i
                    break
                }
            }
            i -= 1
        }
        guard let eocd = eocdOffset else { return nil }

        let totalEntries = Int(readUInt16LE(eocd + 10))
        let cdSize = Int(readUInt32LE(eocd + 12))
        let cdOffset = Int(readUInt32LE(eocd + 16))
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= eocd else { return nil }

        var entries: [String: Data] = [:]
        var pos = cdOffset
        var processed = 0
        var totalDecompressed = 0

        while pos + 46 <= cdOffset + cdSize && processed < totalEntries {
            guard data[pos] == 0x50 && data[pos + 1] == 0x4B && data[pos + 2] == 0x01 && data[pos + 3] == 0x02 else {
                break
            }
            let method = readUInt16LE(pos + 10)
            let expectedCRC = readUInt32LE(pos + 16)
            let compSize = Int(readUInt32LE(pos + 20))
            let uncompSize = Int(readUInt32LE(pos + 24))
            let nameLen = Int(readUInt16LE(pos + 28))
            let extraLen = Int(readUInt16LE(pos + 30))
            let commentLen = Int(readUInt16LE(pos + 32))
            let lfhOffset = Int(readUInt32LE(pos + 42))
            let nextPos = pos + 46 + nameLen + extraLen + commentLen
            guard nextPos <= cdOffset + cdSize else { break }

            let nameData = data[(pos + 46)..<(pos + 46 + nameLen)]
            let fileName = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            pos = nextPos
            processed += 1

            if fileName.hasSuffix("/") || fileName.contains("..") ||
               compSize < 0 || uncompSize < 0 || compSize > maxEntryBytes || uncompSize > maxEntryBytes {
                continue
            }
            guard lfhOffset >= 0, lfhOffset + 30 <= count,
                  data[lfhOffset] == 0x50 && data[lfhOffset + 1] == 0x4B && data[lfhOffset + 2] == 0x03 && data[lfhOffset + 3] == 0x04 else {
                continue
            }
            let lfhNameLen = Int(readUInt16LE(lfhOffset + 26))
            let lfhExtraLen = Int(readUInt16LE(lfhOffset + 28))
            let payloadStart = lfhOffset + 30 + lfhNameLen + lfhExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadStart >= 0, payloadEnd <= count else { continue }

            let slice = data.subdata(in: payloadStart..<payloadEnd)
            var outData: Data?
            if method == 0 {
                guard slice.count <= maxEntryBytes else { continue }
                outData = slice
            } else if method == 8 {
                let remainingBudget = maxTotalDecompressedBytes - totalDecompressed
                guard remainingBudget > 0 else { break }
                outData = inflateRawDeflate(slice, expectedSize: uncompSize, maxBytes: min(maxEntryBytes, remainingBudget))
            }

            if let valid = outData {
                let actualCRC: UInt32 = valid.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return 0 }
                    return UInt32(crc32(0, base, uInt(valid.count)))
                }
                if actualCRC == expectedCRC {
                    totalDecompressed += valid.count
                    entries[fileName] = valid
                }
            }
        }
        return entries
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, maxBytes: Int) -> Data? {
        if compressed.isEmpty { return Data() }
        return compressed.withUnsafeBytes { srcRaw -> Data? in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return nil }
            var stream = z_stream()
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(compressed.count)
            let initRc = inflateInit2_(&stream, -MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
            guard initRc == Z_OK else { return nil }
            defer { inflateEnd(&stream) }

            var decompressed = Data()
            decompressed.reserveCapacity(min(max(expectedSize, 4096), maxBytes))
            let bufferCount = 65536
            var buffer = [UInt8](repeating: 0, count: bufferCount)

            while true {
                let rc: Int32 = buffer.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = dstBase
                    stream.avail_out = uInt(bufferCount)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = bufferCount - Int(stream.avail_out)
                if produced > 0 {
                    if decompressed.count + produced > maxBytes {
                        return nil
                    }
                    decompressed.append(buffer, count: produced)
                }
                if rc == Z_STREAM_END {
                    return decompressed
                }
                if rc != Z_OK {
                    return nil
                }
            }
        }
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
