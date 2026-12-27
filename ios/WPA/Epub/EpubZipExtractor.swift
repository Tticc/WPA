import Foundation
#if canImport(zlib)
import zlib
#endif

enum EpubZipError: LocalizedError {
    case invalidArchive(String)
    case unsafePath(String)
    case unsupportedCompression(UInt16)
    case entryTooLarge(String)
    case archiveTooLarge
    case decompressionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason):
            return "EPUB 压缩包无效：\(reason)"
        case .unsafePath(let path):
            return "EPUB 包含不安全路径：\(path)"
        case .unsupportedCompression(let method):
            return "不支持的 ZIP 压缩方式：\(method)"
        case .entryTooLarge(let name):
            return "EPUB 内部文件过大：\(name)"
        case .archiveTooLarge:
            return "EPUB 解压后总大小超出安全上限"
        case .decompressionFailed(let name):
            return "解压失败：\(name)"
        }
    }
}

enum EpubZipExtractor {
    static let maxSingleEntryBytes: UInt64 = 32 * 1024 * 1024
    static let maxTotalExtractedBytes: UInt64 = 250 * 1024 * 1024

    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralHeaderSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50

    private struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
        let externalAttributes: UInt32
    }

    static func extract(epubURL: URL, to destinationDir: URL) throws {
        let data = try Data(contentsOf: epubURL, options: .mappedIfSafe)
        let bytes = [UInt8](data)
        let entries = try parseCentralDirectory(bytes)

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationDir.path) {
            try fm.removeItem(at: destinationDir)
        }
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let destRoot = destinationDir.standardizedFileURL.path
        let destPrefix = destRoot.hasSuffix("/") ? destRoot : destRoot + "/"
        var totalWritten: UInt64 = 0

        for entry in entries {
            if entry.name.hasSuffix("/") { continue }
            // Skip Unix symlinks (S_IFLNK = 0o120000)
            let fileType = (entry.externalAttributes >> 16) & 0o170000
            if fileType == 0o120000 {
                throw EpubZipError.unsafePath(entry.name)
            }

            let sanitized = try sanitizeRelativePath(entry.name)
            let targetURL = destinationDir.appendingPathComponent(sanitized).standardizedFileURL
            guard targetURL.path.hasPrefix(destPrefix) else {
                throw EpubZipError.unsafePath(entry.name)
            }

            if UInt64(entry.uncompressedSize) > maxSingleEntryBytes {
                throw EpubZipError.entryTooLarge(entry.name)
            }

            let payloadSlice = try localPayloadSlice(bytes, entry: entry)
            let outputData: Data
            switch entry.method {
            case 0:
                outputData = Data(payloadSlice)
            case 8:
                outputData = try inflateRawDeflate(
                    payloadSlice,
                    expectedSize: Int(entry.uncompressedSize),
                    entryName: entry.name
                )
            default:
                throw EpubZipError.unsupportedCompression(entry.method)
            }

            if UInt64(outputData.count) > maxSingleEntryBytes {
                throw EpubZipError.entryTooLarge(entry.name)
            }
            totalWritten += UInt64(outputData.count)
            if totalWritten > maxTotalExtractedBytes {
                throw EpubZipError.archiveTooLarge
            }

            try fm.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try outputData.write(to: targetURL, options: .atomic)
        }
    }

    static func sanitizeRelativePath(_ raw: String) throws -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        if normalized.isEmpty || normalized.hasPrefix("/") || normalized.contains("\0") {
            throw EpubZipError.unsafePath(raw)
        }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else {
            throw EpubZipError.unsafePath(raw)
        }
        for part in parts {
            if part == "." || part == ".." {
                throw EpubZipError.unsafePath(raw)
            }
        }
        return parts.joined(separator: "/")
    }

    private static func parseCentralDirectory(_ bytes: [UInt8]) throws -> [Entry] {
        guard bytes.count >= 22 else {
            throw EpubZipError.invalidArchive("文件过小")
        }
        let maxSearch = min(bytes.count, 65535 + 22)
        let searchStart = bytes.count - maxSearch
        var eocdOffset: Int?
        var idx = bytes.count - 22
        while idx >= searchStart {
            if readUInt32LE(bytes, at: idx) == eocdSignature {
                eocdOffset = idx
                break
            }
            idx -= 1
        }
        guard let eocd = eocdOffset else {
            throw EpubZipError.invalidArchive("缺少 EOCD 结束记录")
        }

        let entryCount = Int(readUInt16LE(bytes, at: eocd + 10))
        let cdSize = Int(readUInt32LE(bytes, at: eocd + 12))
        let cdOffset = Int(readUInt32LE(bytes, at: eocd + 16))
        guard entryCount != 0xFFFF, cdOffset != Int(UInt32.max), cdSize != Int(UInt32.max) else {
            throw EpubZipError.invalidArchive("暂不支持 ZIP64")
        }
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= bytes.count else {
            throw EpubZipError.invalidArchive("中央目录越界")
        }

        var cursor = cdOffset
        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        let cdEnd = cdOffset + cdSize

        for _ in 0..<entryCount {
            guard cursor + 46 <= cdEnd, readUInt32LE(bytes, at: cursor) == centralHeaderSignature else {
                throw EpubZipError.invalidArchive("中央目录记录损坏")
            }
            let method = readUInt16LE(bytes, at: cursor + 10)
            let compressedSize = readUInt32LE(bytes, at: cursor + 20)
            let uncompressedSize = readUInt32LE(bytes, at: cursor + 24)
            let nameLen = Int(readUInt16LE(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, at: cursor + 32))
            let externalAttr = readUInt32LE(bytes, at: cursor + 38)
            let localOffset = readUInt32LE(bytes, at: cursor + 42)

            let nameStart = cursor + 46
            let nextCursor = nameStart + nameLen + extraLen + commentLen
            guard nextCursor <= cdEnd else {
                throw EpubZipError.invalidArchive("中央目录文件名越界")
            }
            let nameBytes = Array(bytes[nameStart..<(nameStart + nameLen)])
            guard let name = String(bytes: nameBytes, encoding: .utf8)
                ?? String(bytes: nameBytes, encoding: .isoLatin1) else {
                throw EpubZipError.invalidArchive("无法解码文件名")
            }
            entries.append(
                Entry(
                    name: name,
                    method: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset,
                    externalAttributes: externalAttr
                )
            )
            cursor = nextCursor
        }
        return entries
    }

    private static func localPayloadSlice(_ bytes: [UInt8], entry: Entry) throws -> ArraySlice<UInt8> {
        let offset = Int(entry.localHeaderOffset)
        guard offset >= 0, offset + 30 <= bytes.count,
              readUInt32LE(bytes, at: offset) == localHeaderSignature else {
            throw EpubZipError.invalidArchive("本地文件头损坏：\(entry.name)")
        }
        let nameLen = Int(readUInt16LE(bytes, at: offset + 26))
        let extraLen = Int(readUInt16LE(bytes, at: offset + 28))
        let dataStart = offset + 30 + nameLen + extraLen
        let dataEnd = dataStart + Int(entry.compressedSize)
        guard dataStart >= 0, dataEnd >= dataStart, dataEnd <= bytes.count else {
            throw EpubZipError.invalidArchive("文件数据越界：\(entry.name)")
        }
        return bytes[dataStart..<dataEnd]
    }

    private static func inflateRawDeflate(
        _ input: ArraySlice<UInt8>,
        expectedSize: Int,
        entryName: String
    ) throws -> Data {
        if input.isEmpty {
            return Data()
        }
        let maxCap = Int(min(maxSingleEntryBytes, UInt64(Int.max / 2)))
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw EpubZipError.decompressionFailed(entryName)
        }
        defer { inflateEnd(&stream) }

        let chunkSize = max(16 * 1024, min(expectedSize + 1024, 512 * 1024))
        var out = Data()
        if expectedSize > 0 && expectedSize <= maxCap {
            out.reserveCapacity(expectedSize)
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let inflateResult: Int32 = input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(rawIn.count)

            while true {
                let step: Int32 = buffer.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_BUF_ERROR
                    }
                    stream.next_out = outBase
                    stream.avail_out = uInt(rawOut.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = buffer.count - Int(stream.avail_out)
                if produced > 0 {
                    if out.count + produced > maxCap {
                        return Z_MEM_ERROR
                    }
                    out.append(contentsOf: buffer[0..<produced])
                }
                if step == Z_STREAM_END {
                    return Z_OK
                }
                if step != Z_OK {
                    return step
                }
                if produced == 0 && stream.avail_in == 0 {
                    return Z_DATA_ERROR
                }
            }
        }

        if inflateResult == Z_MEM_ERROR {
            throw EpubZipError.entryTooLarge(entryName)
        }
        guard inflateResult == Z_OK else {
            throw EpubZipError.decompressionFailed(entryName)
        }
        return out
    }

    private static func readUInt16LE(_ bytes: [UInt8], at index: Int) -> UInt16 {
        UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index])
            | (UInt32(bytes[index + 1]) << 8)
            | (UInt32(bytes[index + 2]) << 16)
            | (UInt32(bytes[index + 3]) << 24)
    }
}
