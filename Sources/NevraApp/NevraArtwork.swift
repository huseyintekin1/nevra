import AppKit

/// Shared vector artwork: modern geometric "N" monogram with emerald gradients.
enum NevraArtwork {
    static let emerald = NSColor(srgbRed: 0.06, green: 0.73, blue: 0.51, alpha: 1) // #10B981
    static let deepEmerald = NSColor(srgbRed: 0.02, green: 0.48, blue: 0.35, alpha: 1) // #047857
    static let cyan = NSColor(srgbRed: 0.08, green: 0.82, blue: 0.76, alpha: 1) // #14B8A6
    static let gold = emerald // Backwards compatibility for callers
    static let ink = NSColor(srgbRed: 0.06, green: 0.12, blue: 0.10, alpha: 1)

    static func draw(in rect: NSRect, happy: Bool = false, monochrome: Bool = false) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState(); defer { c.restoreGState() }
        let s = min(rect.width, rect.height)
        let ox = rect.minX + (rect.width - s) * 0.5
        let oy = rect.minY + (rect.height - s) * 0.5
        c.translateBy(x: ox, y: oy)

        if monochrome {
            c.setFillColor(NSColor.black.cgColor)
            c.setStrokeColor(NSColor.black.cgColor)
            c.addPath(CGPath(roundedRect: CGRect(x: 0.18 * s, y: 0.16 * s, width: 0.16 * s, height: 0.68 * s), cornerWidth: 0.07 * s, cornerHeight: 0.07 * s, transform: nil))
            c.fillPath()
            c.addPath(CGPath(roundedRect: CGRect(x: 0.66 * s, y: 0.16 * s, width: 0.16 * s, height: 0.68 * s), cornerWidth: 0.07 * s, cornerHeight: 0.07 * s, transform: nil))
            c.fillPath()
            c.setLineWidth(0.14 * s)
            c.setLineCap(.round)
            c.move(to: CGPoint(x: 0.26 * s, y: 0.75 * s))
            c.addLine(to: CGPoint(x: 0.74 * s, y: 0.25 * s))
            c.strokePath()
        } else {
            let bgRect = CGRect(x: 0.06 * s, y: 0.06 * s, width: 0.88 * s, height: 0.88 * s)
            let squircle = CGPath(roundedRect: bgRect, cornerWidth: 0.20 * s, cornerHeight: 0.20 * s, transform: nil)
            c.saveGState()
            c.addPath(squircle)
            c.clip()

            let bgColors = [
                NSColor(srgbRed: 0.10, green: 0.13, blue: 0.16, alpha: 1).cgColor,
                NSColor(srgbRed: 0.04, green: 0.06, blue: 0.08, alpha: 1).cgColor
            ] as CFArray
            let bgGrad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: bgColors, locations: [0, 1])!
            c.drawLinearGradient(bgGrad, start: CGPoint(x: 0.5 * s, y: 0.95 * s), end: CGPoint(x: 0.5 * s, y: 0.05 * s), options: [])
            c.restoreGState()

            c.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
            c.setLineWidth(0.02 * s)
            c.addPath(squircle)
            c.strokePath()

            // Crisp upright "N" monogram (bottom-up AppKit coords: y=0.705*s is top, y=0.295*s is bottom)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.setFillColor(NSColor.white.cgColor)
            c.setStrokeColor(NSColor.white.cgColor)
            c.addPath(CGPath(roundedRect: CGRect(x: 0.22 * s, y: 0.22 * s, width: 0.15 * s, height: 0.56 * s), cornerWidth: 0.075 * s, cornerHeight: 0.075 * s, transform: nil))
            c.fillPath()
            c.addPath(CGPath(roundedRect: CGRect(x: 0.63 * s, y: 0.22 * s, width: 0.15 * s, height: 0.56 * s), cornerWidth: 0.075 * s, cornerHeight: 0.075 * s, transform: nil))
            c.fillPath()

            c.setLineWidth(0.145 * s)
            c.setLineCap(.round)
            c.move(to: CGPoint(x: 0.295 * s, y: 0.705 * s))
            c.addLine(to: CGPoint(x: 0.705 * s, y: 0.295 * s))
            c.strokePath()

            c.setBlendMode(.sourceIn)
            let monoColors = [cyan.cgColor, emerald.cgColor, deepEmerald.cgColor] as CFArray
            let monoGrad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: monoColors, locations: [0, 0.45, 1.0])!
            c.drawLinearGradient(monoGrad, start: CGPoint(x: 0.2 * s, y: 0.82 * s), end: CGPoint(x: 0.8 * s, y: 0.18 * s), options: [])
            c.endTransparencyLayer()
        }
    }

    static func mark(size: CGFloat, happy: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in draw(in: rect, happy: happy); return true }
    }

    static func menuIcon(updateAvailable: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            draw(in: rect, monochrome: false)
            if updateAvailable {
                emerald.setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 13, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = updateAvailable ? "Nevra update available" : "Nevra"
        return image
    }
}
