import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let size = n * scale
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let outline = NSBezierPath(
      roundedRect: NSRect(x: 66, y: 66, width: 892, height: 892), xRadius: 202, yRadius: 202)
    NSGradient(
      starting: NSColor(srgbRed: 0.055, green: 0.19, blue: 0.56, alpha: 1),
      ending: NSColor(srgbRed: 0.125, green: 0.52, blue: 1, alpha: 1))!.draw(in: outline, angle: 70)
    func paint(_ coords: [CGPoint], _ color: NSColor) {
      let path = NSBezierPath()
      path.move(to: coords[0])
      for p in coords.dropFirst() { path.line(to: p) }
      path.close()
      color.setFill()
      path.fill()
    }
    paint([.init(x: 510, y: 813), .init(x: 510, y: 390), .init(x: 207, y: 390)], .white)
    paint(
      [.init(x: 562, y: 720), .init(x: 814, y: 390), .init(x: 562, y: 390)],
      NSColor(srgbRed: 0.33, green: 0.94, blue: 0.86, alpha: 1))
    paint(
      [.init(x: 187, y: 336), .init(x: 837, y: 336), .init(x: 725, y: 226), .init(x: 298, y: 226)],
      .white)
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: root.appendingPathComponent(filename))
  }
}
