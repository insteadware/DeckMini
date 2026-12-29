// Draws the disk image's background and writes the Finder window layout (.DS_Store).
//   swift scripts/dmg-layout.swift <mounted volume>
// Dev tool only, not part of the app. It writes .DS_Store itself, so building needs no permission
// to control Finder and no downloaded packages.
import AppKit

let volume = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
// The bottom 58 points stay empty: Finder's path and status bars cover them if someone has those on.
let size = NSSize(width: 720, height: 618)
let iconSize = 96
let items: [(name: String, x: Int, y: Int)] = [
    ("DeckMini.app", 150, 114),
    ("DeckMini Chrome Extension", 150, 300),
    ("Applications", 570, 209),
]

// MARK: Background

func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let ink = rgb(0x1D2430), soft = rgb(0x5A6475), accent = rgb(0x2F6FED), panel = NSColor.white

func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor, width: CGFloat = 600) {
    let p = NSMutableParagraphStyle(); p.lineSpacing = 2
    (s as NSString).draw(with: NSRect(x: x, y: y, width: width, height: 200), options: [.usesLineFragmentOrigin],
                         attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
}
func badge(_ n: String, _ x: CGFloat, _ y: CGFloat, _ d: CGFloat = 26, fill: NSColor = accent) {
    fill.setFill(); NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: d * 0.58, weight: .bold), .foregroundColor: NSColor.white]
    let s = (n as NSString).size(withAttributes: a)
    (n as NSString).draw(at: NSPoint(x: x + (d - s.width) / 2, y: y + (d - s.height) / 2), withAttributes: a)
}
func arrow(from a: NSPoint, to b: NSPoint, bend: CGFloat) {
    let c = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + bend)
    let angle = atan2(b.y - c.y, b.x - c.x), head: CGFloat = 20
    let base = NSPoint(x: b.x - cos(angle) * head * 0.8, y: b.y - sin(angle) * head * 0.8)
    let line = NSBezierPath(); line.lineWidth = 6; line.lineCapStyle = .round
    line.move(to: a)
    line.curve(to: base, controlPoint1: NSPoint(x: a.x + (c.x - a.x) * 0.67, y: a.y + (c.y - a.y) * 0.67),
               controlPoint2: NSPoint(x: base.x + (c.x - base.x) * 0.67, y: base.y + (c.y - base.y) * 0.67))
    accent.setStroke(); line.stroke()
    let tip = NSBezierPath(); tip.move(to: b)
    for side in [0.5, -0.5] { tip.line(to: NSPoint(x: b.x - cos(angle + side) * head * 1.25, y: b.y - sin(angle + side) * head * 1.25)) }
    tip.close(); accent.setFill(); tip.fill()
}

func drawBackground() {
    rgb(0xEEF2F8).setFill(); NSRect(origin: .zero, size: size).fill()
    let title = NSFont.systemFont(ofSize: 16, weight: .semibold), small = NSFont.systemFont(ofSize: 12)
    badge("1", 28, 22); text("Drag DeckMini to Applications", 64, 25, title, ink)
    badge("2", 28, 206); text("Using Chrome? Drag the extension too", 64, 209, title, ink)
    arrow(from: NSPoint(x: 222, y: 114), to: NSPoint(x: 496, y: 186), bend: -26)
    arrow(from: NSPoint(x: 222, y: 306), to: NSPoint(x: 496, y: 236), bend: 26)
    let box = NSRect(x: 20, y: 402, width: size.width - 40, height: 158)
    panel.setFill(); NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
    badge("3", 36, 418); text("Turn the extension on in Chrome", 72, 421, title, ink)
    let bold = NSFont.systemFont(ofSize: 13, weight: .semibold)
    let steps = [("a", "Open the extensions page", "Type chrome://extensions\nin the address bar."),
                 ("b", "Turn on Developer mode", "The switch is at the top\nright. Leave it on."),
                 ("c", "Click Load unpacked", "Pick the extension folder\nin Applications.")]
    for (i, s) in steps.enumerated() {
        let x = 36 + CGFloat(i) * 220
        badge(s.0, x, 456, 20, fill: soft)
        text(s.1, x + 27, 457, bold, ink, width: 190); text(s.2, x + 27, 476, small, soft, width: 190)
        if i < 2 { text("›", x + 200, 452, NSFont.systemFont(ofSize: 24, weight: .medium), soft) }
    }
    text("Steps 2 and 3 are optional. They let a key minimize windows or quit Chrome for just one profile.\nDo step 3 again in each profile you want this for.", 36, 517, NSFont.systemFont(ofSize: 11.5), soft, width: 660)
}

func rep(scale: Int) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .retagging(with: .sRGB)!
    r.size = size
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: r)!
    g.cgContext.translateBy(x: 0, y: size.height); g.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: g.cgContext, flipped: true)
    drawBackground()
    NSGraphicsContext.restoreGraphicsState()
    return r
}
let folder = volume.appendingPathComponent(".background", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let picture = folder.appendingPathComponent("background.tiff")
try NSBitmapImageRep.representationOfImageReps(in: [rep(scale: 1), rep(scale: 2)], using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!.write(to: picture)

// MARK: .DS_Store

extension Data {
    mutating func be<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
}
func plist(_ d: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) }
/// Classic alias, which Finder stores for background pictures.
func alias(_ url: URL) -> Data {
    typealias NewAlias = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>, OptionBits, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>, UnsafeMutablePointer<DarwinBoolean>?) -> OSStatus
    typealias HandleSize = @convention(c) (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int
    let lib = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW)
    let new = unsafeBitCast(dlsym(lib, "FSNewAliasFromPath"), to: NewAlias.self), length = unsafeBitCast(dlsym(lib, "GetHandleSize"), to: HandleSize.self)
    var handle: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
    precondition(new(nil, url.path, 0, &handle, nil) == 0, "could not make the background alias")
    return Data(bytes: handle!.pointee!, count: length(handle!))
}

struct Record { var name: String, id: String, type: String, value: Data }
func blob(_ d: Data) -> Data { var o = Data(); o.be(UInt32(d.count)); return o + d }
func location(_ x: Int, _ y: Int) -> Data {
    var d = Data(); d.be(UInt32(x)); d.be(UInt32(y)); d.append(contentsOf: [255, 255, 255, 255, 255, 255, 0, 0]); return blob(d)
}
var one = Data(); one.be(UInt32(1))
let titleBar = 32
var records = [
    Record(name: ".", id: "bwsp", type: "blob", value: blob(plist([
        "WindowBounds": "{{240, 160}, {\(Int(size.width)), \(Int(size.height) + titleBar)}}", "ShowSidebar": false, "ContainerShowSidebar": false,
        "ShowToolbar": false, "ShowTabView": false, "ShowStatusBar": false, "ShowPathbar": false, "PreviewPaneVisibility": false, "SidebarWidth": 0]))),
    Record(name: ".", id: "icvp", type: "blob", value: blob(plist([
        "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": alias(picture), "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0, "iconSize": Double(iconSize), "textSize": 12.0, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "arrangeBy": "none", "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false]))),
    Record(name: ".", id: "pBBk", type: "blob", value: blob(try picture.bookmarkData())),
    Record(name: ".", id: "vSrn", type: "long", value: one),
    Record(name: ".background", id: "Iloc", type: "blob", value: location(150, 900)),
]
records += items.map { Record(name: $0.name, id: "Iloc", type: "blob", value: location($0.x, $0.y)) }
records.sort { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }

// One B-tree leaf inside a "buddy allocator" file. Blocks: 0 = bookkeeping, 1 = tree header, 2 = leaf.
var leaf = Data(); leaf.be(UInt32(0)); leaf.be(UInt32(records.count))
for r in records {
    leaf.be(UInt32(r.name.utf16.count)); r.name.utf16.forEach { leaf.be($0) }
    leaf.append(contentsOf: Array(r.id.utf8) + Array(r.type.utf8)); leaf.append(r.value)
}
var leafBits = 12; while 1 << leafBits < leaf.count { leafBits += 1 }
var tree = Data(); for v in [2, 0, records.count, 1, 0x1000] { tree.be(UInt32(v)) }
// Addresses are relative to byte 4 and aligned to the block's size.
let rootAt = 0x800, treeAt = 0x40, leafAt = max(1 << leafBits, 0x1000)
var root = Data(); root.be(UInt32(3)); root.be(UInt32(0))
for (at, bits) in [(rootAt, 11), (treeAt, 5), (leafAt, leafBits)] { root.be(UInt32(at | bits)) }
for _ in 3..<256 { root.be(UInt32(0)) }
root.be(UInt32(1)); root.append(4); root.append(contentsOf: Array("DSDB".utf8)); root.be(UInt32(1))
// Free blocks per size: everything below 2 GB that the three blocks don't cover.
let used = [(rootAt, 0x800), (treeAt, 0x20), (leafAt, 1 << leafBits), (0, 0x20)]
var free = [[Int]](repeating: [], count: 32)
func split(_ at: Int, _ bits: Int) {
    let end = at + 1 << bits
    if !used.contains(where: { $0.0 < end && at < $0.0 + $0.1 }) { free[bits].append(at); return }
    if used.contains(where: { $0.0 <= at && end <= $0.0 + $0.1 }) || bits <= 5 { return }
    split(at, bits - 1); split(at + 1 << (bits - 1), bits - 1)
}
split(0, 31)
for list in free { root.be(UInt32(list.count)); list.forEach { root.be(UInt32($0)) } }
precondition(root.count <= 0x800)
var file = Data(count: 4 + leafAt + 1 << leafBits)
func put(_ d: Data, _ at: Int) { file.replaceSubrange(at..<at + d.count, with: d) }
var header = Data(); header.be(UInt32(1)); header.append(contentsOf: Array("Bud1".utf8))
header.be(UInt32(rootAt)); header.be(UInt32(0x800)); header.be(UInt32(rootAt))
put(header, 0); put(root, 4 + rootAt); put(tree, 4 + treeAt); put(leaf, 4 + leafAt)
try file.write(to: volume.appendingPathComponent(".DS_Store"))
print("Laid out \(volume.lastPathComponent)")
