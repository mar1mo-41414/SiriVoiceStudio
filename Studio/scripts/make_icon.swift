// アプリのアイコンを描いて Resources/AppIcon.icns を作る。絵を変えたときだけ実行する。
//   swift scripts/make_icon.swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let body = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 186 * s, yRadius: 186 * s)
    NSGradient(colors: [NSColor(red: 0.98, green: 0.50, blue: 0.66, alpha: 1), NSColor(red: 0.42, green: 0.32, blue: 0.86, alpha: 1)])!.draw(in: body, angle: -60)
    NSColor.white.setFill()
    for (i, h) in [150, 330, 520, 270, 420, 200].enumerated() {
        let height = CGFloat(h) * s
        NSBezierPath(roundedRect: NSRect(x: (247 + CGFloat(i) * 94) * s, y: 512 * s - height / 2, width: 60 * s, height: height), xRadius: 30 * s, yRadius: 30 * s).fill()
    }
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
exit(p.terminationStatus)
