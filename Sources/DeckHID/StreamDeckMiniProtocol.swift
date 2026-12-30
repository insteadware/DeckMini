import Foundation

// ⚠️ NOT FULLY VERIFIED ON HARDWARE.
//
// Every constant in this file comes from public protocol documentation and open-source
// reference implementations (python-elgato-streamdeck, MIT; the elgato-streamdeck Rust crate
// read as a factual reference only). DeckMini is in use on a real Stream Deck Mini, but the full
// checklist has not been run. See HARDWARE_TESTS.md — correct values here, and only here, after testing.
//
// Note: the project brief describes Mini key images as "small JPEGs". The reference
// implementations agree the Mini family uses 80×80 24-bit **BMP** images. We follow the
// references and record this as a hardware test item (HW-IMG-1).

/// Everything device-specific about the Stream Deck Mini, in one place.
public enum StreamDeckMiniProtocol {
    public static let verifiedOnHardware = false

    // MARK: USB identifiers
    public static let vendorID: UInt16 = 0x0fd9

    public struct Model: Sendable, Equatable {
        public let productID: UInt16
        public let name: String
        /// Length of the serial-number feature report.
        public let serialReportLength: Int
        /// Report ID used to read the firmware version.
        public let firmwareReportID: UInt8
    }

    public static let models: [Model] = [
        Model(productID: 0x0063, name: "Stream Deck Mini", serialReportLength: 17, firmwareReportID: 0x04),
        Model(productID: 0x0090, name: "Stream Deck Mini Mk2", serialReportLength: 32, firmwareReportID: 0x04),
        Model(productID: 0x00b3, name: "Stream Deck Mini Discord Edition", serialReportLength: 32, firmwareReportID: 0x04),
        Model(productID: 0x00b8, name: "Stream Deck Mini Mk2 Module", serialReportLength: 32, firmwareReportID: 0xA1),
    ]

    public static func model(vendorID: UInt16, productID: UInt16) -> Model? {
        guard vendorID == Self.vendorID else { return nil }
        return models.first { $0.productID == productID }
    }

    // MARK: Geometry
    public static let keyCount = 6
    public static let keyColumns = 3
    public static let keyRows = 2

    // MARK: Input reports
    /// Input report: [reportID=0x01, key0, key1, …, key5]; non-zero = pressed.
    public static let inputReportID: UInt8 = 0x01
    public static let inputReportLength = 1 + keyCount
    /// Byte offset of key 0's state in the input report.
    public static let inputKeyStateOffset = 1

    /// Parse an input report into key states. Returns nil for unrelated/short reports.
    public static func parseKeyStates(_ report: [UInt8]) -> [Bool]? {
        guard report.count >= inputKeyStateOffset + keyCount, report[0] == inputReportID else { return nil }
        return (0..<keyCount).map { report[inputKeyStateOffset + $0] != 0 }
    }

    /// Physical key index → logical (layout) index. Identity for the Mini per references.
    public static func logicalKey(fromDeviceKey k: Int) -> Int { k }

    // MARK: Feature reports
    public static let featureReportLength = 17

    public static func brightnessReport(percent: Int) -> [UInt8] {
        let p = UInt8(max(0, min(100, percent)))
        return padded([0x05, 0x55, 0xAA, 0xD1, 0x01, p], to: featureReportLength)
    }

    public static func resetReport() -> [UInt8] {
        padded([0x0B, 0x63], to: featureReportLength)
    }

    public static let serialReportID: UInt8 = 0x03
    /// String payload in serial/firmware feature reports starts at this offset.
    public static let featureStringOffset = 5

    public static func parseFeatureString(_ report: [UInt8]) -> String {
        guard report.count > featureStringOffset else { return "" }
        let bytes = report[featureStringOffset...].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Key images
    // If HW-IMG-1/2 fail, things to try in order:
    //  1. Orientation: rotation 270 / flips swapped (text sideways or mirrored).
    //  2. Key index base: `key` instead of `key + 1` in the header (image on the wrong key).
    //  3. Page index base: 1-based pages (used by the original 15-key Stream Deck).
    //  4. Format: JPEG with 8-byte headers (the Mk2-style protocol) if a firmware revision needs it.
    public static let imageWidth = 80
    public static let imageHeight = 80
    /// Transform applied before encoding: rotate counter-clockwise, then flips.
    public static let imageRotationCCW = 90
    public static let imageFlipHorizontal = false
    public static let imageFlipVertical = true

    public static let imageReportLength = 1024
    public static let imageReportHeaderLength = 16
    public static var imagePayloadPerReport: Int { imageReportLength - imageReportHeaderLength }

    /// Header for one image output report.
    /// [0x02, 0x01, pageIndex(0-based), 0x00, isLast, key+1, 0×10]
    public static func imageReportHeader(key: Int, page: Int, isLast: Bool) -> [UInt8] {
        var h = [UInt8](repeating: 0, count: imageReportHeaderLength)
        h[0] = 0x02
        h[1] = 0x01
        h[2] = UInt8(truncatingIfNeeded: page)
        h[3] = 0x00
        h[4] = isLast ? 1 : 0
        h[5] = UInt8(truncatingIfNeeded: key + 1)
        return h
    }

    /// Split an encoded image into padded 1024-byte output reports.
    public static func imageReports(key: Int, encodedImage: [UInt8]) -> [[UInt8]] {
        precondition((0..<keyCount).contains(key), "key out of range")
        var reports: [[UInt8]] = []
        var offset = 0
        var page = 0
        repeat {
            let chunk = min(imagePayloadPerReport, encodedImage.count - offset)
            let isLast = offset + chunk >= encodedImage.count
            var r = imageReportHeader(key: key, page: page, isLast: isLast)
            r.append(contentsOf: encodedImage[offset..<(offset + chunk)])
            r.append(contentsOf: [UInt8](repeating: 0, count: imageReportLength - r.count))
            reports.append(r)
            offset += chunk
            page += 1
        } while offset < encodedImage.count
        return reports
    }

    // MARK: Timing assumptions
    /// How often to look for a device when none is connected.
    public static let reconnectPollInterval: TimeInterval = 2.0
    /// Backstop for transports that wake on input, queued output and shutdown.
    public static let idleReadTimeoutMs: Int32 = 1_000
    /// Bounds outbound latency on transports without an interruptible wait.
    public static let readTimeoutMs: Int32 = 50

    static func padded(_ bytes: [UInt8], to length: Int) -> [UInt8] {
        bytes + [UInt8](repeating: 0, count: max(0, length - bytes.count))
    }
}

/// An 8-bit RGB image, row-major, top-left origin.
public struct RGBImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8] // width*height*3

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 3)
        self.width = width; self.height = height; self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8) = (0, 0, 0)) {
        self.width = width; self.height = height
        var p = [UInt8](); p.reserveCapacity(width * height * 3)
        for _ in 0..<(width * height) { p.append(fill.0); p.append(fill.1); p.append(fill.2) }
        self.pixels = p
    }

    public func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 3
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }

    /// Rotate counter-clockwise by a multiple of 90°.
    public func rotatedCCW(_ degrees: Int) -> RGBImage {
        let turns = ((degrees / 90) % 4 + 4) % 4
        var img = self
        for _ in 0..<turns {
            var out = [UInt8](repeating: 0, count: img.pixels.count)
            let w = img.width, h = img.height
            // CCW: new(x', y') with new width = h, new height = w; source (x, y) → (y, w-1-x)
            for y in 0..<h {
                for x in 0..<w {
                    let nx = y, ny = w - 1 - x
                    let src = (y * w + x) * 3, dst = (ny * h + nx) * 3
                    out[dst] = img.pixels[src]; out[dst + 1] = img.pixels[src + 1]; out[dst + 2] = img.pixels[src + 2]
                }
            }
            img = RGBImage(width: h, height: w, pixels: out)
        }
        return img
    }

    public func flipped(horizontal: Bool, vertical: Bool) -> RGBImage {
        guard horizontal || vertical else { return self }
        var out = [UInt8](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                let sx = horizontal ? width - 1 - x : x
                let sy = vertical ? height - 1 - y : y
                let src = (sy * width + sx) * 3, dst = (y * width + x) * 3
                out[dst] = pixels[src]; out[dst + 1] = pixels[src + 1]; out[dst + 2] = pixels[src + 2]
            }
        }
        return RGBImage(width: width, height: height, pixels: out)
    }
}

public enum KeyImageEncoder {
    /// Apply the Mini's orientation transform and encode as a 24-bit bottom-up BMP.
    public static func encodeForMini(_ image: RGBImage) -> [UInt8] {
        precondition(image.width == StreamDeckMiniProtocol.imageWidth && image.height == StreamDeckMiniProtocol.imageHeight,
                     "key image must be \(StreamDeckMiniProtocol.imageWidth)×\(StreamDeckMiniProtocol.imageHeight)")
        let oriented = image
            .rotatedCCW(StreamDeckMiniProtocol.imageRotationCCW)
            .flipped(horizontal: StreamDeckMiniProtocol.imageFlipHorizontal, vertical: StreamDeckMiniProtocol.imageFlipVertical)
        return bmp24(oriented)
    }

    /// 24-bit BITMAPINFOHEADER BMP, BGR, bottom-up rows, 4-byte row padding.
    public static func bmp24(_ img: RGBImage) -> [UInt8] {
        let rowSize = (img.width * 3 + 3) & ~3
        let dataSize = rowSize * img.height
        let fileSize = 54 + dataSize
        var b = [UInt8]()
        b.reserveCapacity(fileSize)
        func le32(_ v: Int) { for i in 0..<4 { b.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        func le16(_ v: Int) { b.append(UInt8(v & 0xFF)); b.append(UInt8((v >> 8) & 0xFF)) }
        b += [0x42, 0x4D]; le32(fileSize); le32(0); le32(54)
        le32(40); le32(img.width); le32(img.height); le16(1); le16(24); le32(0); le32(dataSize)
        le32(3780); le32(3780); le32(0); le32(0)
        let pad = rowSize - img.width * 3
        for y in stride(from: img.height - 1, through: 0, by: -1) {
            for x in 0..<img.width {
                let (r, g, bl) = img.pixel(x, y)
                b.append(bl); b.append(g); b.append(r)
            }
            for _ in 0..<pad { b.append(0) }
        }
        return b
    }
}
