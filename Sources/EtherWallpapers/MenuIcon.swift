import AppKit

/// The menu bar icon: the app icon drawn small, a screen frame with hills and a play button,
/// like DualPad's. While the desktop isn't playing a video, the play button fades out.
enum MenuIcon {
    static func image(playing: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            // Same geometry as Resources/Icon/generate.py: its 720×500 frame at x 140, y 250 on a
            // 1000 canvas (y down), scaled to 18.5 pt wide.
            let s: CGFloat = 18.5 / 720
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 1.75 + (x - 140) * s, y: 1.6 + (750 - y) * s) }
            let frame = NSRect(origin: p(140, 750), size: NSSize(width: 720 * s, height: 500 * s))

            let lineWidth: CGFloat = 1.5
            let outline = NSBezierPath(
                roundedRect: frame.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), xRadius: 3.2, yRadius: 3.2)
            outline.lineWidth = lineWidth
            NSColor.black.setStroke()
            outline.stroke()

            // Hills, clipped to the inside of the frame with a gap.
            let ink = NSColor.black
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame.insetBy(dx: 2.6, dy: 2.6), xRadius: 1.2, yRadius: 1.2).addClip()
            ink.setFill()
            for (x, y, r) in [(360, 790, 250), (700, 850, 270)] as [(CGFloat, CGFloat, CGFloat)] {
                let c = p(x, y)
                NSBezierPath(ovalIn: NSRect(x: c.x - r * s, y: c.y - r * s, width: 2 * r * s, height: 2 * r * s)).fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            // Play button, a little lower than in the app icon so it clears the frame at this size.
            let center = p(606, 445), h: CGFloat = 4.8
            let play = NSBezierPath()
            play.move(to: NSPoint(x: center.x - h * 0.40, y: center.y + h / 2))
            play.line(to: NSPoint(x: center.x + h * 0.47, y: center.y))
            play.line(to: NSPoint(x: center.x - h * 0.40, y: center.y - h / 2))
            play.close()
            play.lineJoinStyle = .round

            // Cut a gap around it out of the hills (not the frame), then draw it. The stroke rounds
            // its corners; a transparency layer keeps stroke and fill one even shade when faded.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: frame.insetBy(dx: lineWidth, dy: lineWidth)).addClip()
            NSGraphicsContext.current?.compositingOperation = .clear
            play.lineWidth = 2.4
            play.stroke()
            play.fill()
            NSGraphicsContext.restoreGraphicsState()

            guard let context = NSGraphicsContext.current?.cgContext else { return true }
            context.setAlpha(playing ? 1 : 0.35)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            ink.set()
            play.lineWidth = 0.7
            play.stroke()
            play.fill()
            context.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = playing ? "Ether Wallpapers, playing" : "Ether Wallpapers, paused"
        return image
    }
}
