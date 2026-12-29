import AppKit

@MainActor
final class RegionSelector: NSObject {
    private let window: SelectionWindow
    private let selectionView: SelectionView

    init(screen: NSScreen, completion: @escaping (CGRect?) -> Void) {
        selectionView = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), completion: completion)
        window = SelectionWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false,
            screen: screen
        )
        super.init()
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.contentView = selectionView
        selectionView.owningWindow = window
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(selectionView)
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate func close() { window.close() }
}

@MainActor
private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class SelectionView: NSView {
    weak var owningWindow: NSWindow?
    private let completion: (CGRect?) -> Void
    private var anchor: CGPoint?
    private var current: CGPoint?

    init(frame: NSRect, completion: @escaping (CGRect?) -> Void) {
        self.completion = completion
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        bounds.fill()
        if let rect = selection {
            NSColor.black.withAlphaComponent(0.05).setFill()
            rect.fill()
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 2
            outline.stroke()
        }
        let hint = "Drag to record part of the screen · Esc to cancel"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = hint.size(withAttributes: attrs)
        let pill = NSRect(x: (bounds.width - size.width - 44) / 2, y: 30,
                          width: size.width + 44, height: size.height + 24)
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        hint.draw(at: NSPoint(x: pill.minX + 22, y: pill.minY + 12), withAttributes: attrs)

        let cancel = NSRect(x: bounds.maxX - 94, y: bounds.maxY - 58, width: 78, height: 38)
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        NSBezierPath(roundedRect: cancel, xRadius: 19, yRadius: 19).fill()
        let cancelLabel = "Cancel"
        let cancelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let cancelSize = cancelLabel.size(withAttributes: cancelAttrs)
        cancelLabel.draw(at: NSPoint(x: cancel.midX - cancelSize.width / 2,
                                     y: cancel.midY - cancelSize.height / 2), withAttributes: cancelAttrs)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if cancelRect.contains(point) {
            owningWindow?.close()
            completion(nil)
            return
        }
        anchor = point
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        guard let selection, selection.width >= 32, selection.height >= 32 else { return }
        owningWindow?.close()
        completion(selection)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { owningWindow?.close(); completion(nil) } else { super.keyDown(with: event) }
    }

    private var selection: CGRect? {
        guard let anchor, let current else { return nil }
        return CGRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                      width: abs(current.x - anchor.x), height: abs(current.y - anchor.y))
    }

    private var cancelRect: CGRect { CGRect(x: bounds.maxX - 94, y: bounds.maxY - 58, width: 78, height: 38) }

}
