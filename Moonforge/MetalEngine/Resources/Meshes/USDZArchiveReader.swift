//
//  USDZArchiveReader.swift
//  Moonforge
//
//  Created on 19.12.26.
//

import Foundation

/// Read-only reader for uncompressed USDZ (ZIP store) archives.
/// Uses memory-mapped file data so only requested texture entries are read into memory.
final class USDZArchiveReader {
    struct Entry {
        let localHeaderOffset: Int
        let size: Int
        let compressionMethod: UInt16
    }

    private let data: Data
    private let entries: [String: Entry]

    init(url: URL) throws {
        let fileData = try Data(contentsOf: url, options: .mappedIfSafe)
        self.data = fileData
        self.entries = try Self.parseCentralDirectory(in: fileData)
    }

    var entryNames: [String] {
        Array(entries.keys).sorted()
    }

    func extractData(for entryPath: String) throws -> Data {
        let normalized = Self.normalizePath(entryPath)
        guard let entry = entries[normalized] else {
            throw MetalError.modelLoadingFailed("USDZ entry not found: \(entryPath)")
        }
        guard entry.compressionMethod == 0 else {
            throw MetalError.modelLoadingFailed(
                "Unsupported USDZ compression method \(entry.compressionMethod) for \(entryPath)"
            )
        }
        let headerOffset = entry.localHeaderOffset
        let localHeaderSize = 30
        guard headerOffset >= 0, headerOffset <= data.count - localHeaderSize else {
            throw MetalError.modelLoadingFailed("Corrupt USDZ local header offset for \(entryPath)")
        }
        let signature = readUInt32(at: headerOffset)
        guard signature == 0x0403_4b50 else {
            throw MetalError.modelLoadingFailed("Invalid USDZ local header signature for \(entryPath)")
        }
        let nameLength = Int(readUInt16(at: headerOffset + 26))
        let extraLength = Int(readUInt16(at: headerOffset + 28))
        let (afterHeader, headerOverflow) = headerOffset.addingReportingOverflow(localHeaderSize)
        let (afterName, nameOverflow) = afterHeader.addingReportingOverflow(nameLength)
        let (payloadStart, extraOverflow) = afterName.addingReportingOverflow(extraLength)
        let (payloadEnd, sizeOverflow) = payloadStart.addingReportingOverflow(entry.size)
        guard !headerOverflow, !nameOverflow, !extraOverflow, !sizeOverflow,
              payloadStart >= 0, payloadEnd >= payloadStart, payloadEnd <= data.count else {
            throw MetalError.modelLoadingFailed("Corrupt USDZ entry bounds for \(entryPath)")
        }
        return data.subdata(in: payloadStart..<payloadEnd)
    }

    /// Parses ModelIO-style embedded paths such as `/path/to/Model.usdz[0/texture.png]`.
    static func parseEmbeddedReference(_ rawPath: String) -> (archivePath: String, entryPath: String)? {
        guard rawPath.hasSuffix("]"), let openBracket = rawPath.lastIndex(of: "[") else {
            return nil
        }
        let archivePath = String(rawPath[..<openBracket])
        let entryStart = rawPath.index(after: openBracket)
        let entryEnd = rawPath.index(before: rawPath.endIndex)
        let entryPath = String(rawPath[entryStart..<entryEnd])
        guard !archivePath.isEmpty, !entryPath.isEmpty else {
            return nil
        }
        return (archivePath, entryPath)
    }

    private static func normalizePath(_ path: String) -> String {
        var result = path.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("./") {
            result.removeFirst(2)
        }
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        return result
    }

    private static func parseCentralDirectory(in data: Data) throws -> [String: Entry] {
        guard let eocdOffset = findEOCD(in: data) else {
            throw MetalError.modelLoadingFailed("Invalid USDZ archive: missing ZIP end-of-central-directory")
        }
        let totalEntries = Int(readUInt16(in: data, at: eocdOffset + 10))
        let directorySize = Int(readUInt32(in: data, at: eocdOffset + 12))
        let directoryOffset = Int(readUInt32(in: data, at: eocdOffset + 16))
        let (directoryEnd, overflow) = directoryOffset.addingReportingOverflow(directorySize)
        guard !overflow, directoryOffset >= 0, directoryEnd <= data.count else {
            throw MetalError.modelLoadingFailed("Invalid USDZ central directory bounds")
        }

        var result: [String: Entry] = [:]
        result.reserveCapacity(totalEntries)
        var cursor = directoryOffset
        let fixedHeaderSize = 46

        for _ in 0..<totalEntries {
            guard cursor <= directoryEnd - fixedHeaderSize else {
                throw MetalError.modelLoadingFailed("Truncated USDZ central directory header")
            }
            guard readUInt32(in: data, at: cursor) == 0x0201_4b50 else {
                throw MetalError.modelLoadingFailed("Invalid USDZ central directory signature")
            }
            let compression = readUInt16(in: data, at: cursor + 10)
            let compressedSize = Int(readUInt32(in: data, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(in: data, at: cursor + 24))
            let nameLength = Int(readUInt16(in: data, at: cursor + 28))
            let extraLength = Int(readUInt16(in: data, at: cursor + 30))
            let commentLength = Int(readUInt16(in: data, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(in: data, at: cursor + 42))

            let nameStart = cursor + fixedHeaderSize
            let (nameEnd, nameOverflow) = nameStart.addingReportingOverflow(nameLength)
            let (nextAfterExtra, extraOverflow) = nameEnd.addingReportingOverflow(extraLength)
            let (nextCursor, commentOverflow) = nextAfterExtra.addingReportingOverflow(commentLength)
            guard !nameOverflow, !extraOverflow, !commentOverflow, nextCursor <= directoryEnd else {
                throw MetalError.modelLoadingFailed("Corrupt USDZ central directory entry lengths")
            }
            let nameData = data.subdata(in: nameStart..<nameEnd)
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw MetalError.modelLoadingFailed("Invalid UTF-8 entry name in USDZ central directory")
            }
            let size = compression == 0 ? uncompressedSize : compressedSize
            result[normalizePath(rawName)] = Entry(
                localHeaderOffset: localHeaderOffset,
                size: size,
                compressionMethod: compression
            )
            cursor = nextCursor
        }
        return result
    }

    private static func findEOCD(in data: Data) -> Int? {
        let minEOCDSize = 22
        let maxCommentLength = 65_535
        guard data.count >= minEOCDSize else { return nil }
        let searchStart = max(0, data.count - minEOCDSize - maxCommentLength)
        var offset = data.count - minEOCDSize
        while offset >= searchStart {
            if readUInt32(in: data, at: offset) == 0x0605_4b50 {
                return offset
            }
            offset -= 1
        }
        return nil
    }

    private func readUInt16(at offset: Int) -> UInt16 {
        Self.readUInt16(in: data, at: offset)
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        Self.readUInt32(in: data, at: offset)
    }

    private static func readUInt16(in data: Data, at offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset])
            | (UInt16(data[data.startIndex + offset + 1]) << 8)
    }

    private static func readUInt32(in data: Data, at offset: Int) -> UInt32 {
        UInt32(data[data.startIndex + offset])
            | (UInt32(data[data.startIndex + offset + 1]) << 8)
            | (UInt32(data[data.startIndex + offset + 2]) << 16)
            | (UInt32(data[data.startIndex + offset + 3]) << 24)
    }
}
