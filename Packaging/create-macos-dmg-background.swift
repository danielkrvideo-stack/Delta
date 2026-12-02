import AppKit
import Foundation

let output = CommandLine.arguments.dropFirst().first.map(URL.init(fileURLWithPath:))
    ?? URL(fileURLWithPath: "delta-install.png")
let width = 960
let height = 600
let scale = 2

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width * scale,
    pixelsHigh: height * scale,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fputs("Unable to create the Delta installer background image.\n", stderr)
    exit(EXIT_FAILURE)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
graphics.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

let canvas = NSRect(x: 0, y: 0, width: width, height: height)
NSGradient(colors: [
    NSColor(calibratedRed: 0.97, green: 0.98, blue: 1.0, alpha: 1),
    NSColor(calibratedRed: 0.91, green: 0.94, blue: 1.0, alpha: 1)
])!.draw(in: canvas, angle: 90)

let panel = NSBezierPath(roundedRect: NSRect(x: 30, y: 28, width: 900, height: 544), xRadius: 28, yRadius: 28)
NSColor(calibratedWhite: 1, alpha: 0.72).setFill()
panel.fill()

let accent = NSColor(calibratedRed: 0.25, green: 0.38, blue: 0.93, alpha: 1)
let title = "Добро пожаловать в Delta" as NSString
title.draw(in: NSRect(x: 0, y: 507, width: width, height: 40), withAttributes: [
    .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
    .foregroundColor: NSColor(calibratedRed: 0.13, green: 0.17, blue: 0.30, alpha: 1),
    .paragraphStyle: centeredParagraph()
])

let subtitle = "Перетащите значок Delta в «Программы», чтобы установить" as NSString
subtitle.draw(in: NSRect(x: 0, y: 470, width: width, height: 28), withAttributes: [
    .font: NSFont.systemFont(ofSize: 17),
    .foregroundColor: NSColor(calibratedRed: 0.36, green: 0.40, blue: 0.52, alpha: 1),
    .paragraphStyle: centeredParagraph()
])

let line = NSBezierPath()
line.lineWidth = 5
line.lineCapStyle = .round
line.move(to: NSPoint(x: 402, y: 309))
line.line(to: NSPoint(x: 548, y: 309))
line.move(to: NSPoint(x: 526, y: 331))
line.line(to: NSPoint(x: 548, y: 309))
line.line(to: NSPoint(x: 526, y: 287))
accent.setStroke()
line.stroke()

let footer = "После копирования откройте Delta из папки «Программы»." as NSString
footer.draw(in: NSRect(x: 0, y: 70, width: width, height: 22), withAttributes: [
    .font: NSFont.systemFont(ofSize: 14),
    .foregroundColor: NSColor(calibratedRed: 0.43, green: 0.47, blue: 0.58, alpha: 1),
    .paragraphStyle: centeredParagraph()
])

NSGraphicsContext.restoreGraphicsState()
guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fputs("Unable to encode the Delta installer background image.\n", stderr)
    exit(EXIT_FAILURE)
}
do {
    try png.write(to: output, options: .atomic)
} catch {
    fputs("Unable to save the Delta installer background image: \(error.localizedDescription)\n", stderr)
    exit(EXIT_FAILURE)
}

func centeredParagraph() -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    return style
}
