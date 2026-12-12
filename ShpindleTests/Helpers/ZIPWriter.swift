// Purpose: Minimal write-only ZIP archive creator, used to build EPUB
// fixtures in tests.
//
// Key decisions:
// - Uses Stored (method 0) for simplicity and reliability.
// - CRC32 computed using the zlib crc32() function via Compression.
// - Matches ZIP format structures used by ZIPReader for round-trip compatibility.
// - Static methods only — no mutable state.
//
// @coordinates-with: ZIPReader.swift

import Foundation
import Compression

// MARK: - ZIPWriter

/// Creates ZIP archives in memory from named data entries.
enum ZIPWriter {

    /// A single file to include in the archive.
    struct Entry: Sendable {
        /// Relative path within the archive (e.g., "metadata.json").
        let name: String
        /// File contents.
        let data: Data
    }

    // MARK: - Archive Creation

    /// Creates a ZIP archive containing the given entries.
    ///
    /// Uses Stored (no compression) method for simplicity.
    /// The resulting Data can be written to disk or uploaded directly.
    ///
    /// - Parameter entries: Files to include in the archive.
    /// - Returns: Complete ZIP archive as Data.
    /// - Throws: If entry names cannot be encoded as UTF-8.
    static func createArchive(entries: [Entry]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var localOffsets: [Int] = []

        for entry in entries {
            guard let nameData = entry.name.data(using: .utf8) else {
                throw ZIPWriterError.invalidEntryName(entry.name)
            }

            let crc = crc32Checksum(entry.data)
            let fileSize = UInt32(entry.data.count)
            let nameLength = UInt16(nameData.count)

            // Record offset for central directory
            localOffsets.append(archive.count)

            // --- Local File Header ---
            archive.appendUInt32LE(0x04034b50) // signature
            archive.appendUInt16LE(20)          // version needed (2.0)
            archive.appendUInt16LE(0)           // general purpose bit flag
            archive.appendUInt16LE(0)           // compression method (stored)
            archive.appendUInt16LE(0)           // last mod time
            archive.appendUInt16LE(0)           // last mod date
            archive.appendUInt32LE(crc)         // CRC-32
            archive.appendUInt32LE(fileSize)    // compressed size
            archive.appendUInt32LE(fileSize)    // uncompressed size
            archive.appendUInt16LE(nameLength)  // filename length
            archive.appendUInt16LE(0)           // extra field length
            archive.append(nameData)            // filename
            archive.append(entry.data)          // file data

            // --- Central Directory Entry ---
            centralDirectory.appendUInt32LE(0x02014b50) // signature
            centralDirectory.appendUInt16LE(20)          // version made by
            centralDirectory.appendUInt16LE(20)          // version needed
            centralDirectory.appendUInt16LE(0)           // general purpose bit flag
            centralDirectory.appendUInt16LE(0)           // compression method
            centralDirectory.appendUInt16LE(0)           // last mod time
            centralDirectory.appendUInt16LE(0)           // last mod date
            centralDirectory.appendUInt32LE(crc)         // CRC-32
            centralDirectory.appendUInt32LE(fileSize)    // compressed size
            centralDirectory.appendUInt32LE(fileSize)    // uncompressed size
            centralDirectory.appendUInt16LE(nameLength)  // filename length
            centralDirectory.appendUInt16LE(0)           // extra field length
            centralDirectory.appendUInt16LE(0)           // file comment length
            centralDirectory.appendUInt16LE(0)           // disk number start
            centralDirectory.appendUInt16LE(0)           // internal file attributes
            centralDirectory.appendUInt32LE(0)           // external file attributes
            centralDirectory.appendUInt32LE(UInt32(localOffsets.last!)) // offset
            centralDirectory.append(nameData)            // filename
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // --- End of Central Directory Record ---
        archive.appendUInt32LE(0x06054b50)          // signature
        archive.appendUInt16LE(0)                    // disk number
        archive.appendUInt16LE(0)                    // disk with CD
        archive.appendUInt16LE(UInt16(entries.count)) // entries on this disk
        archive.appendUInt16LE(UInt16(entries.count)) // total entries
        archive.appendUInt32LE(cdSize)               // CD size
        archive.appendUInt32LE(cdOffset)             // CD offset
        archive.appendUInt16LE(0)                    // comment length

        return archive
    }

    private static func crc32Checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer -> UInt32 in
            guard let baseAddress = buffer.baseAddress else { return 0 }
            var crc: UInt32 = 0
            crc = crc ^ 0xFFFFFFFF
            let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
            for i in 0..<data.count {
                let index = Int((crc ^ UInt32(bytes[i])) & 0xFF)
                crc = Self.crc32Table[index] ^ (crc >> 8)
            }
            return crc ^ 0xFFFFFFFF
        }
    }

    /// CRC32 lookup table (polynomial 0xEDB88320).
    private static let crc32Table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                if crc & 1 != 0 {
                    crc = 0xEDB88320 ^ (crc >> 1)
                } else {
                    crc = crc >> 1
                }
            }
            table[i] = crc
        }
        return table
    }()

}

// MARK: - ZIPWriterError

enum ZIPWriterError: Error, Sendable {
    case invalidEntryName(String)
}

// MARK: - Data Helpers

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
