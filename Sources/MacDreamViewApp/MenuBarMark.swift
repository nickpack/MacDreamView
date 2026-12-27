import AppKit

@MainActor
enum MenuBarMark {
    static let active = image(syncing: true)
    static let inactive = image(syncing: false)

    private static func image(syncing: Bool) -> NSImage {
        let mark = NSImage(size: NSSize(width: 21, height: 16), flipped: false) { _ in
            NSColor.black.setStroke()
            let screen = NSBezierPath(roundedRect: NSRect(x: 4.75, y: 5, width: 11.5, height: 8.25),
                                      xRadius: 1.5, yRadius: 1.5)
            screen.lineWidth = 1.3
            screen.stroke()

            let stand = NSBezierPath()
            stand.lineWidth = 1.3
            stand.lineCapStyle = .round
            stand.move(to: NSPoint(x: 10.5, y: 5))
            stand.line(to: NSPoint(x: 10.5, y: 2.5))
            stand.move(to: NSPoint(x: 8.25, y: 2.5))
            stand.line(to: NSPoint(x: 12.75, y: 2.5))
            stand.stroke()

            NSColor.black.setFill()
            let height: CGFloat = syncing ? 7 : 2
            for x in [1.0, 18.0] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 9.1 - height / 2, width: 2, height: height),
                             xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        // Let AppKit tint the icon to match the menu bar's appearance.
        mark.isTemplate = true
        return mark
    }
}
