import AppKit
import simd

// Run scripts/build-icon.sh to package the icon. Pass a second argument to
// this generator to export the same geometry as a Wavefront OBJ with materials.
typealias V = SIMD3<Double>
let output = CommandLine.arguments[1]
let resolution = 3072
let scale = Double(resolution) / 1024
let tilt = 0.64
let yaw = 0.59
let elevation = 0.49
func upright(_ p: V) -> V {
  V(p.x, p.y * cos(tilt) + p.z * sin(tilt), p.z * cos(tilt) - p.y * sin(tilt))
}
func camera(_ p: V) -> V {
  let q = upright(p)
  let depth = q.x * sin(yaw) + q.z * cos(yaw)
  return V(
    q.x * cos(yaw) - q.z * sin(yaw),
    q.y * cos(elevation) - depth * sin(elevation),
    depth * cos(elevation) + q.y * sin(elevation))
}

struct Vertex {
  let point: V
  let color: V
}
struct Part {
  var name: String
  var diffuse: V
  var vertices: [Vertex] = []
  var faces: [(Int, Int, Int)] = []
  static let count = 4 * 17

  // Loft consecutive rounded rectangles from back to front. Each ring is
  // shared by adjacent surfaces so the bevel and shell meet exactly.
  mutating func ring(
    _ w: Double, _ h: Double, _ r: Double, _ center: V,
    _ shade: (V) -> V
  ) {
    let start = vertices.count
    for j in 0..<Self.count {
      let corner = j / 17
      let a = (Double(corner) + Double(j % 17) / 16) * .pi / 2
      let n = V(cos(a), sin(a), 0)
      let offset = V(corner == 0 || corner == 3 ? w - r : r - w, corner < 2 ? h - r : r - h, 0)
      vertices.append(Vertex(point: center + offset + n * r, color: shade(n)))
      if start > 0 {
        let i = start + j
        let k = start + (j + 1) % Self.count
        faces.append((i - Self.count, k - Self.count, k))
        faces.append((i - Self.count, k, i))
      }
    }
  }
  mutating func close() {
    let last = vertices.count - Self.count
    for i in 1..<(Self.count - 1) {
      faces.append((0, i + 1, i))
      faces.append((last, last + i, last + i + 1))
    }
  }
}
func graphite(_ v: Double) -> V { V(v, v * 1.025, v * 1.095) }
func light(_ n: V) -> Double { max(0, 0.48 + n.y * 0.46 - n.x * 0.22) }
var parts: [Part] = []
var stand = Part(name: "Stand", diffuse: graphite(43))
for (z, w, h, r, b) in [
  (-0.66, 0.305, 0.048, 0.044, 25.0), (-0.64, 0.337, 0.086, 0.07, 43),
  (-0.59, 0.37, 0.128, 0.09, 51), (-0.15, 0.456, 0.311, 0.064, 35),
  (-0.085, 0.463, 0.343, 0.055, 16),
] {
  let bottom = -0.40 - z * tan(tilt) + (z < -0.63 ? 0.018 : 0)
  stand.ring(w, h, r, V(0, bottom + h, z)) { n in graphite(b + 24 * n.y) }
}
stand.close()
parts.append(stand)

var shell = Part(name: "Enclosure", diffuse: graphite(33))
func bezel(_ inset: Double, _ z: Double, _ base: Double, _ highlight: Double) {
  shell.ring(0.5 - inset, 0.4 - inset, 0.069 - inset, V(0, 0, z)) { n in
    graphite(base + light(n) * highlight)
  }
}
bezel(0.019, -0.119, 13, 23)
bezel(0.006, -0.110, 26, 45)
bezel(0.004, -0.104, 14, 27)
bezel(0.006, -0.101, 6, 5)
bezel(0.005, -0.098, 6, 5)
bezel(0, -0.094, 42, 58)
bezel(0, -0.013, 52, 69)
bezel(0.002, -0.006, 74, 87)
bezel(0.006, -0.002, 52, 92)
bezel(0.011, 0, 21, 25)
shell.close()
parts.append(shell)

let colors = [
  V(255, 196, 65), V(172, 126, 247), V(40, 205, 182),
  V(242, 99, 180), V(65, 147, 255), V(100, 110, 247),
]
var keys: [V] = []
for (index, color) in colors.enumerated() {
  let center = V(Double(index % 3 - 1) * 0.244, index < 3 ? 0.126 : -0.118, 0)
  keys.append(center)
  var key = Part(name: "Key_\(index+1)", diffuse: graphite(21))
  func rim(_ w: Double, _ z: Double, _ b: Double, _ specular: Double) {
    key.ring(w, w, w - 0.069, center + V(0, 0, z)) { n in
      let reflection = pow(max(0, 0.8 * n.y - 0.6 * n.x), 10)
      return graphite(b + specular * (light(n) + reflection))
    }
  }
  rim(0.115, -0.001, 24, 48)
  rim(0.114, 0.003, 6, 3)
  rim(0.109, 0.005, 5, 3)
  rim(0.108, 0.031, 12, 26)
  rim(0.106, 0.038, 29, 74)
  rim(0.102, 0.042, 54, 112)
  rim(0.098, 0.044, 12, 30)
  rim(0.094, 0.0445, 8, 21)
  key.close()
  parts.append(key)
  var lens = Part(name: "LCD_\(index+1)", diffuse: color)
  lens.ring(0.095, 0.095, 0.026, center + V(0, 0, 0.043)) { _ in color * 0.4 }
  lens.ring(0.093, 0.093, 0.024, center + V(0, 0, 0.046)) { _ in color }
  lens.close()
  parts.append(lens)
}

if CommandLine.arguments.count > 2 {
  let url = URL(fileURLWithPath: CommandLine.arguments[2])
  let mtl = url.deletingPathExtension().appendingPathExtension("mtl")
  var obj = "mtllib \(mtl.lastPathComponent)\n"
  var materials = ""
  var offset = 1
  for p in parts {
    obj += "o \(p.name)\nusemtl \(p.name)\n"
    let c = p.diffuse / 255
    materials += "newmtl \(p.name)\nKd \(c.x) \(c.y) \(c.z)\nKs 0.24 0.24 0.24\nNs 70\n"
    for v in p.vertices {
      let q = upright(v.point)
      obj += "v \(q.x) \(q.y) \(q.z)\n"
    }
    for (i, j, k) in p.faces { obj += "f \(offset+i) \(offset+j) \(offset+k)\n" }
    offset += p.vertices.count
  }
  try obj.write(to: url, atomically: true, encoding: .utf8)
  try materials.write(to: mtl, atomically: true, encoding: .utf8)
}

// Orthographic projection and a depth buffer hide every interior edge.
let points = parts.flatMap { $0.vertices.map { camera($0.point) } }
let lo = points.reduce(points[0], simd_min)
let hi = points.reduce(points[0], simd_max)
let mid = (lo + hi) * 0.5
let zoom = 742 * scale / max(hi.x - lo.x, hi.y - lo.y)
func project(_ p: V) -> V { (camera(p) - mid) * zoom + V(512, 528, 0) * scale }
func paint(_ p: V, _ color: V, _ name: String) -> V {
  if name == "Enclosure" && p.z > -0.00001 {
    var value = 33 + 14 * p.y - 12 * p.x
    for c in keys {
      let q = simd_max(simd_abs(p - c - V(0.008, -0.014, 0)) - 0.074, V.zero)
      let d = max(0, length(q) - 0.038)
      value *= 1 - 0.85 * exp(-1900 * d * d)
    }
    return graphite(value)
  }
  if name.hasPrefix("LCD"), p.z > 0.04599 {
    let uv = (p - keys[Int(name.suffix(1))! - 1]) / 0.093
    let x = uv.x
    let y = uv.y
    let glow = exp(-1.15 * ((x + 0.3) * (x + 0.3) + (y - 0.38) * (y - 0.38)))
    let falloff = 0.89 + y * 0.13 - 0.14 * pow(max(abs(x), abs(y)), 4)
    let base = color * falloff
    let sheen = 0.34 * glow + 0.12 * exp(-130 * (y - 0.94) * (y - 0.94))
    return base + (V(repeating: 255) - base) * sheen
  }
  return color
}
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: resolution, pixelsHigh: resolution,
  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
  bytesPerRow: resolution * 4, bitsPerPixel: 32)!
let pixels = bitmap.bitmapData!
pixels.initialize(repeating: 0, count: resolution * resolution * 4)
var depth = [Double](repeating: -.infinity, count: resolution * resolution)
for part in parts {
  let screen = part.vertices.map { project($0.point) }
  for (i, j, k) in part.faces {
    let a = screen[i]
    let b = screen[j]
    let c = screen[k]
    let u = b - a
    let v = c - a
    let det = u.x * v.y - u.y * v.x
    if det <= 0 { continue }
    let low = simd_min(a, simd_min(b, c))
    let high = simd_max(a, simd_max(b, c))
    let r = part.vertices[i]
    let s = part.vertices[j]
    let t = part.vertices[k]
    for y in Int(low.y)...Int(high.y) {
      for x in Int(low.x)...Int(high.x) {
        let dx = Double(x) + 0.5 - a.x
        let dy = Double(y) + 0.5 - a.y
        let h = (dx * v.y - dy * v.x) / det
        let l = (dy * u.x - dx * u.y) / det
        let f = 1 - h - l
        if min(f, h, l) < -1e-9 { continue }
        let idx = (resolution - y - 1) * resolution + x
        let z = a.z + h * u.z + l * v.z
        if z <= depth[idx] { continue }
        depth[idx] = z
        let pos = r.point * f + s.point * h + t.point * l
        let rgb = paint(pos, r.color * f + s.color * h + t.color * l, part.name)
        for channel in 0..<3 { pixels[idx * 4 + channel] = UInt8(clamping: Int(rgb[channel])) }
        pixels[idx * 4 + 3] = 255
      }
    }
  }
}
let result = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
  bytesPerRow: 4096, bitsPerPixel: 32)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
let ctx = NSGraphicsContext.current!.cgContext
ctx.interpolationQuality = .high
let rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
ctx.clear(rect)
func gray(_ v: Double, _ alpha: Double = 1) -> NSColor {
  NSColor(srgbRed: v, green: v, blue: v, alpha: alpha)
}
let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 64, dy: 64), xRadius: 204, yRadius: 204)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: gray(0, 0.24).cgColor)
gray(0.86).setFill()
tile.fill()
ctx.restoreGState()
// Keep the light above the device and let it roll off gently at the corners.
ctx.saveGState()
tile.addClip()
let backdrop = NSGradient(colors: [
  gray(1), gray(0.995), gray(0.97), gray(0.918), gray(0.845)
])!
let center = CGPoint(x: 488, y: 620)
backdrop.draw(fromCenter: center, radius: 0, toCenter: center, radius: 710,
              options: .drawsAfterEndingLocation)
tile.lineWidth = 12
gray(1, 0.62).setStroke()
tile.stroke()
ctx.restoreGState()
tile.lineWidth = 2
gray(0.44, 0.36).setStroke()
tile.stroke()
ctx.saveGState()
tile.addClip()
ctx.setShadow(offset: CGSize(width: 2, height: -33), blur: 48, color: gray(0, 0.34).cgColor)
ctx.draw(bitmap.cgImage!, in: rect)
ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()
try result.representation(using: .png, properties: [:])!.write(
  to: URL(fileURLWithPath: output), options: .atomic)
