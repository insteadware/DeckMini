import Foundation

/// A portable `.deckmini` layout file: a ZIP (store method) containing exactly
///
///     manifest.json            format id + version, schema version, app version, date
///     layout.json              the DeckConfig
///     icons/<uuid>.png         imported key images referenced by the layout
///
/// Reading is strict: only those names are accepted, sizes are capped, compression,
/// encryption and ZIP64 are rejected, every CRC is checked, the layout goes through the normal
/// migration + validation path, and images are only ever stored under validated ids (so a file
/// can never write outside DeckMini's icons folder).
public enum LayoutArchive {
    public static let fileExtension = "deckmini"
    public static let formatID = "deckmini-layout"
    public static let formatVersion = 1

    public static let maxArchiveBytes = 64 * 1024 * 1024
    public static let maxEntries = 1024
    public static let maxLayoutBytes = 4 * 1024 * 1024

    public struct Manifest: Codable, Equatable, Sendable {
        public var format: String
        public var formatVersion: Int
        public var schemaVersion: Int
        public var appVersion: String
        public var exportedAt: String
    }

    public struct Imported: Sendable {
        public var config: DeckConfig
        /// Image id → PNG data, for every image the layout still references.
        public var icons: [String: Data]
        /// Image ids the layout referenced but the file did not contain (their keys fall back
        /// to the automatic icon).
        public var missingIcons: [String]
        public var manifest: Manifest
        public var migratedFrom: Int?
    }

    public enum ArchiveError: Error, Equatable, CustomStringConvertible {
        case tooLarge
        case notALayoutFile
        case unsupportedEntry(String)
        case newerFormat(Int)
        case missingLayout
        case invalidLayout(String)

        public var code: String {
            switch self {
            case .tooLarge: return "E_LAYOUT_TOO_LARGE"
            case .notALayoutFile: return "E_LAYOUT_NOT_ARCHIVE"
            case .unsupportedEntry: return "E_LAYOUT_ENTRY"
            case .newerFormat: return "E_LAYOUT_NEWER"
            case .missingLayout: return "E_LAYOUT_MISSING"
            case .invalidLayout: return "E_LAYOUT_INVALID"
            }
        }

        public var description: String {
            switch self {
            case .tooLarge: return "The file is too large to be a DeckMini layout."
            case .notALayoutFile: return "This isn't a DeckMini layout file, or it is damaged."
            case .unsupportedEntry(let n): return "The file contains something DeckMini doesn't accept (\(n.prefix(60)))."
            case .newerFormat(let v): return "This layout was made by a newer version of DeckMini (format \(v)). Update DeckMini to import it."
            case .missingLayout: return "The file has no layout in it."
            case .invalidLayout(let why): return "The layout in this file isn't valid: \(why)"
            }
        }
    }

    // MARK: Export

    public static func export(config: DeckConfig, icons: IconStore, appVersion: String, date: Date = Date()) throws -> Data {
        let manifest = Manifest(format: formatID, formatVersion: formatVersion, schemaVersion: config.version,
                                appVersion: appVersion, exportedAt: ISO8601DateFormatter().string(from: date))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var zip = ZipWriter()
        zip.add(name: "manifest.json", data: try enc.encode(manifest), date: date)
        zip.add(name: "layout.json", data: try ConfigStore.encode(config), date: date)
        for id in config.referencedImageIDs.sorted() {
            guard let url = icons.url(for: id), let png = try? Data(contentsOf: url) else { continue }
            zip.add(name: "icons/\(id)", data: png, date: date)
        }
        let data = zip.finish()
        // Never hand out a file that import would refuse.
        do { _ = try read(data) } catch ArchiveError.notALayoutFile { throw ArchiveError.tooLarge }
        return data
    }

    // MARK: Import

    public static func read(_ data: Data) throws -> Imported {
        guard data.count <= maxArchiveBytes else { throw ArchiveError.tooLarge }
        let entries: [String: Data]
        do { entries = try ZipReader.entries(in: data, maxEntries: maxEntries) } catch {
            throw ArchiveError.notALayoutFile
        }

        var iconData: [String: Data] = [:]
        for (name, bytes) in entries {
            switch name {
            case "manifest.json", "layout.json":
                continue
            case let n where n.hasPrefix("icons/"):
                let id = String(n.dropFirst("icons/".count))
                guard IconStore.isValidID(id), bytes.count <= IconStore.maxStoredBytes, IconStore.isPNG(bytes) else {
                    throw ArchiveError.unsupportedEntry(n)
                }
                iconData[id] = bytes
            default:
                throw ArchiveError.unsupportedEntry(name)
            }
        }

        guard let manifestData = entries["manifest.json"],
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
              manifest.format == formatID else { throw ArchiveError.notALayoutFile }
        guard manifest.formatVersion <= formatVersion else { throw ArchiveError.newerFormat(manifest.formatVersion) }
        guard let layoutData = entries["layout.json"] else { throw ArchiveError.missingLayout }
        guard layoutData.count <= maxLayoutBytes else { throw ArchiveError.tooLarge }

        var config: DeckConfig
        let migratedFrom: Int?
        do { (config, migratedFrom) = try ConfigStore.decode(layoutData) } catch let e as ConfigError {
            if case .futureVersion(let v) = e { throw ArchiveError.newerFormat(v) }
            throw ArchiveError.invalidLayout(e.description)
        }

        // Keys whose image isn't in the file fall back to their automatic icon.
        let referenced = config.referencedImageIDs
        let missing = referenced.subtracting(iconData.keys).sorted()
        if !missing.isEmpty {
            let missingSet = Set(missing)
            for fi in config.folders.indices {
                for pi in config.folders[fi].pages.indices {
                    for si in config.folders[fi].pages[pi].slots.indices {
                        config.folders[fi].pages[pi].slots[si].style.removeMissingImages(missingSet)
                    }
                }
            }
        }
        // Only keep images the layout uses.
        iconData = iconData.filter { referenced.contains($0.key) }
        return Imported(config: config, icons: iconData, missingIcons: missing, manifest: manifest, migratedFrom: migratedFrom)
    }
}

/// Minimal reader for store-method ZIPs written by `ZipWriter`. Anything else is rejected.
public enum ZipReader {
    public enum ZipError: Error, Equatable {
        case truncated, noDirectory, tooManyEntries, unsupported(String), badName, duplicate, crcMismatch
    }

    public static func entries(in data: Data, maxEntries: Int) throws -> [String: Data] {
        let bytes = [UInt8](data)
        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= bytes.count else { throw ZipError.truncated }
            return Int(bytes[o]) | Int(bytes[o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int {
            guard o >= 0, o + 4 <= bytes.count else { throw ZipError.truncated }
            return Int(bytes[o]) | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2]) << 16 | Int(bytes[o + 3]) << 24
        }

        // End of central directory: last 22 bytes, or earlier if there is a comment (≤ 64 KiB).
        guard bytes.count >= 22 else { throw ZipError.truncated }
        var eocd = -1
        var i = bytes.count - 22
        let stop = max(0, bytes.count - 22 - 65_535)
        while i >= stop {
            if try u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.noDirectory }
        let count = try u16(eocd + 10)
        let cdSize = try u32(eocd + 12)
        let cdOffset = try u32(eocd + 16)
        guard count <= maxEntries else { throw ZipError.tooManyEntries }
        guard cdOffset + cdSize <= eocd, count != 0xFFFF, cdOffset != 0xFFFF_FFFF else { throw ZipError.unsupported("zip64") }

        var out: [String: Data] = [:]
        var total = 0
        var p = cdOffset
        for _ in 0..<count {
            guard try u32(p) == 0x02014b50 else { throw ZipError.noDirectory }
            let flags = try u16(p + 8)
            let method = try u16(p + 10)
            let crc = UInt32(try u32(p + 16))
            let compSize = try u32(p + 20)
            let size = try u32(p + 24)
            let nameLen = try u16(p + 28)
            let extraLen = try u16(p + 30)
            let commentLen = try u16(p + 32)
            let localOffset = try u32(p + 42)
            guard flags & 0x1 == 0 else { throw ZipError.unsupported("encrypted") }
            guard method == 0, compSize == size else { throw ZipError.unsupported("compressed") }
            guard p + 46 + nameLen <= bytes.count else { throw ZipError.truncated }
            guard let name = String(bytes: bytes[(p + 46)..<(p + 46 + nameLen)], encoding: .utf8),
                  !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
                  !name.split(separator: "/").contains("..") else { throw ZipError.badName }

            // Local header: same name, then the data.
            guard try u32(localOffset) == 0x04034b50 else { throw ZipError.truncated }
            let lNameLen = try u16(localOffset + 26)
            let lExtraLen = try u16(localOffset + 28)
            let start = localOffset + 30 + lNameLen + lExtraLen
            guard start + size <= cdOffset else { throw ZipError.truncated }
            guard lNameLen == nameLen, bytes[(localOffset + 30)..<(localOffset + 30 + nameLen)]
                .elementsEqual(bytes[(p + 46)..<(p + 46 + nameLen)]) else { throw ZipError.badName }
            // Entries that share data could otherwise expand a small file enormously.
            total += size
            guard total <= bytes.count else { throw ZipError.unsupported("overlapping entries") }
            let body = Data(bytes[start..<(start + size)])
            guard CRC32.checksum(body) == crc else { throw ZipError.crcMismatch }
            guard out[name] == nil else { throw ZipError.duplicate }
            out[name] = body
            p += 46 + nameLen + extraLen + commentLen
        }
        return out
    }
}
