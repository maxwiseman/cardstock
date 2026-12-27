import AppKit
import CoreGraphics

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255,
        alpha: alpha)
}
let dir = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func draw(_ s: Int, mac: Bool) throws -> String {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let g = CGContext(
        data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    g.scaleBy(x: CGFloat(s) / 1024, y: CGFloat(s) / 1024)
    func gradient(_ rect: CGRect, _ radius: CGFloat, _ a: Int, _ b: Int, shadow: Bool = true) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if shadow {
            g.saveGState()
            g.setShadow(
                offset: CGSize(width: 0, height: -CGFloat(s) * 0.017), blur: CGFloat(s) * 0.029,
                color: color(0x180940, 0.45))
            g.addPath(path)
            g.setFillColor(color(b))
            g.fillPath()
            g.restoreGState()
        }
        g.saveGState()
        g.addPath(path)
        g.clip()
        let colors = [color(a), color(b)] as CFArray
        g.drawLinearGradient(
            CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!,
            start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        g.addPath(path)
        g.setStrokeColor(color(0xffffff, 0.42))
        g.setLineWidth(6)
        g.strokePath()
        g.restoreGState()
    }
    if mac {
        g.translateBy(x: 100, y: 100)
        g.scaleBy(x: 0.805, y: 0.805)
    }
    gradient(CGRect(x: 0, y: 0, width: 1024, height: 1024), mac ? 219 : 0, 0x9086ff, 0x4236bc, shadow: mac)
    g.translateBy(x: 512, y: 492)
    for (i, c) in [(2, 0xf09560), (1, 0xffd470), (0, 0xfff7eb)] {
        g.saveGState()
        g.rotate(by: CGFloat(-8 + 10 * i) * .pi / 180)
        g.translateBy(x: CGFloat(20 - 20 * i), y: CGFloat(60 * i - 66))
        gradient(
            CGRect(x: -334, y: -212, width: 668, height: 424), 66, i == 0 ? 0xffffff : i == 1 ? 0xffed93 : 0xffc096, c)
        if i == 0 {
            g.setFillColor(color(0x6152d5))
            func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
                g.move(to: CGPoint(x: x, y: y + r))
                for k in 1...4 {
                    let a = CGFloat(k) * .pi / 2
                    g.addQuadCurve(to: CGPoint(x: x + r * sin(a), y: y + r * cos(a)), control: CGPoint(x: x, y: y))
                }
                g.fillPath()
            }
            star(-15, 4, 154)
            star(101, 96, 53)
            star(-130, -90, 40)
        }
        g.restoreGState()
    }
    let file = (mac ? "mac-" : "ios-") + String(s) + ".png"
    let rep = NSBitmapImageRep(cgImage: g.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(file))
    return file
}
var images = [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": try draw(1024, mac: false)]]
for s in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        images.append([
            "idiom": "mac", "size": "\(s)x\(s)", "scale": "\(scale)x", "filename": try draw(s * scale, mac: true),
        ])
    }
}
let info = ["author": "xcode", "version": 1] as [String: Any]
try JSONSerialization.data(withJSONObject: ["images": images, "info": info], options: [.prettyPrinted, .sortedKeys])
    .write(to: dir.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": info], options: [.prettyPrinted, .sortedKeys]).write(
    to: dir.deletingLastPathComponent().appendingPathComponent("Contents.json"))
