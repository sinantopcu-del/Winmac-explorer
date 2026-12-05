import Cocoa

guard CommandLine.arguments.count > 1 else {
    fatalError("Usage: IconGen <output.png>")
}
let outPath = CommandLine.arguments[1]
let size: CGFloat = 1024

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Rounded macOS squircle background
let bgRect = NSRect(x: 64, y: 64, width: 896, height: 896)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 196, yRadius: 196)
let bgGrad = NSGradient(
    starting: NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.18, green: 0.22, blue: 0.31, alpha: 1.0)
)!
bgGrad.draw(in: bgPath, angle: 90)

NSColor(white: 1.0, alpha: 0.12).setStroke()
bgPath.lineWidth = 8
bgPath.stroke()

// Windows-style golden folder back
let backPath = NSBezierPath()
backPath.move(to: NSPoint(x: 200, y: 260))
backPath.line(to: NSPoint(x: 200, y: 720))
backPath.curve(to: NSPoint(x: 250, y: 770), controlPoint1: NSPoint(x: 200, y: 750), controlPoint2: NSPoint(x: 220, y: 770))
backPath.line(to: NSPoint(x: 430, y: 770))
backPath.line(to: NSPoint(x: 500, y: 700))
backPath.line(to: NSPoint(x: 774, y: 700))
backPath.curve(to: NSPoint(x: 824, y: 650), controlPoint1: NSPoint(x: 804, y: 700), controlPoint2: NSPoint(x: 824, y: 680))
backPath.line(to: NSPoint(x: 824, y: 260))
backPath.close()
NSColor(calibratedRed: 0.87, green: 0.61, blue: 0.14, alpha: 1.0).setFill()
backPath.fill()

// Folder front body
let frontRect = NSRect(x: 200, y: 230, width: 624, height: 410)
let frontPath = NSBezierPath(roundedRect: frontRect, xRadius: 42, yRadius: 42)
let folderGrad = NSGradient(
    starting: NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.22, alpha: 1.0),
    ending: NSColor(calibratedRed: 1.00, green: 0.85, blue: 0.42, alpha: 1.0)
)!
folderGrad.draw(in: frontPath, angle: 90)

// Accent blue search lens badge
let lensCenter = NSPoint(x: 680, y: 340)
let lensRadius: CGFloat = 130
let handlePath = NSBezierPath()
handlePath.lineWidth = 42
handlePath.lineCapStyle = .round
handlePath.move(to: NSPoint(x: lensCenter.x + 88, y: lensCenter.y - 88))
handlePath.line(to: NSPoint(x: lensCenter.x + 175, y: lensCenter.y - 175))
NSColor(calibratedRed: 0.25, green: 0.58, blue: 0.98, alpha: 1.0).setStroke()
handlePath.stroke()

let lensCircle = NSBezierPath(ovalIn: NSRect(
    x: lensCenter.x - lensRadius,
    y: lensCenter.y - lensRadius,
    width: lensRadius * 2,
    height: lensRadius * 2
))
NSColor(calibratedRed: 0.14, green: 0.20, blue: 0.30, alpha: 0.94).setFill()
lensCircle.fill()
NSColor(calibratedRed: 0.30, green: 0.64, blue: 1.00, alpha: 1.0).setStroke()
lensCircle.lineWidth = 28
lensCircle.stroke()

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Generated icon:", outPath)
