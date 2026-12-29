import Foundation

/// Imported key images, stored as PNG files in DeckMini's own `icons/` folder next to the config.
///
/// The config refers to images only by an opaque id (`<uuid>.png`), never by an arbitrary path,
/// so a config file cannot point DeckMini at files elsewhere on disk. Decoding/resizing of the
/// user's chosen image happens in the platform layer; this type only stores already-encoded PNGs.
public struct IconStore: Sendable {
    public let directory: URL
    /// Largest PNG accepted after the platform layer has resized it.
    public static let maxStoredBytes = 2 * 1024 * 1024

    public init(directory: URL) { self.directory = directory }
    public init(paths: AppPaths) { self.directory = paths.configDirectory.appendingPathComponent("icons", isDirectory: true) }

    public enum StoreError: Error, Equatable { case tooLarge, notPNG, writeFailed(String) }

    /// `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.png`, lowercase hex.
    public static func isValidID(_ id: String) -> Bool {
        guard id.hasSuffix(".png") else { return false }
        let stem = String(id.dropLast(4))
        guard stem.count == 36, let uuid = UUID(uuidString: stem) else { return false }
        return uuid.uuidString.lowercased() == stem
    }

    public func url(for id: String) -> URL? {
        guard Self.isValidID(id) else { return nil }
        return directory.appendingPathComponent(id)
    }

    /// Largest width/height accepted. DeckMini writes 256 px images; a small file can otherwise
    /// declare a huge picture that takes gigabytes to draw.
    public static let maxPixels = 512

    /// PNG signature and header, with acceptable dimensions.
    public static func isPNG(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(24))
        guard head.count == 24, head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              Array(head[12..<16]) == Array("IHDR".utf8) else { return false }
        func size(_ at: Int) -> Int { head[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        return (1...maxPixels).contains(size(16)) && (1...maxPixels).contains(size(20))
    }

    /// Store PNG data and return its new id.
    public func store(png data: Data) throws -> String {
        try store(png: data, id: UUID().uuidString.lowercased() + ".png")
    }

    /// Store PNG data under a given (validated) id — used when importing a layout file.
    @discardableResult
    public func store(png data: Data, id: String) throws -> String {
        guard Self.isValidID(id) else { throw StoreError.writeFailed("invalid id") }
        guard data.count <= Self.maxStoredBytes else { throw StoreError.tooLarge }
        guard Self.isPNG(data) else { throw StoreError.notPNG }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(id), options: [.atomic])
        } catch {
            throw StoreError.writeFailed(error.localizedDescription)
        }
        return id
    }

    /// Store images from a layout file. An id that already belongs to a different picture gets a new
    /// one (and `config` is updated), so an import never changes images other layouts still use.
    public func storeImported(_ images: [String: Data], config: inout DeckConfig) throws {
        var renamed: [String: String] = [:]
        for (id, png) in images {
            if let file = url(for: id), let existing = try? Data(contentsOf: file) {
                if existing != png { renamed[id] = try store(png: png) }
            } else {
                try store(png: png, id: id)
            }
        }
        config.renameImages(renamed)
    }

    /// Image ids mentioned in any `config*.json` in `directory`: the current layout, its backup,
    /// pre-import copies and set-aside unreadable files. The text is searched rather than decoded, so
    /// damaged files and files from newer versions count too. nil = something could not be read.
    public static func idsMentioned(inConfigsAt directory: URL) -> Set<String>? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return nil }
        var ids = Set<String>()
        for name in names where name.hasPrefix("config") && name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
            let bytes = [UInt8](data), suffix = Array(".png".utf8)
            guard bytes.count >= 40 else { continue }
            for end in 36...(bytes.count - 4) where bytes[end] == suffix[0] && bytes[end..<(end + 4)].elementsEqual(suffix) {
                let id = String(decoding: bytes[(end - 36)..<(end + 4)], as: UTF8.self)
                if isValidID(id) { ids.insert(id) }
            }
        }
        return ids
    }

    /// Delete stored images that no config references. Only touches valid ids in our own folder.
    @discardableResult
    public func removeUnreferenced(keeping ids: Set<String>) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        for name in names where Self.isValidID(name) && !ids.contains(name) {
            if (try? fm.removeItem(at: directory.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }
}
