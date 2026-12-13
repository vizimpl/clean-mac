import AppKit

// Rysuje ikonę 1024×1024: gradient turkus→niebieski, biały dysk z iskrami.
let out = CommandLine.arguments[1]
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.78, blue: 0.75, alpha: 1),
                    NSColor(calibratedRed: 0.13, green: 0.38, blue: 0.95, alpha: 1)])!.draw(in: path, angle: -60)
func symbol(_ name: String, _ pt: CGFloat, _ at: NSPoint) {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    guard let s = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
    s.draw(in: NSRect(x: at.x - s.size.width / 2, y: at.y - s.size.height / 2, width: s.size.width, height: s.size.height))
}
symbol("internaldrive.fill", 330, NSPoint(x: 490, y: 470))
symbol("sparkles", 190, NSPoint(x: 700, y: 690))
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
