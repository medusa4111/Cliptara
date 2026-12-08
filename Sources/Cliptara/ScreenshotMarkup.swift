import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

enum MarkupTool: Int, CaseIterable {
    case arrow, rectangle, highlighter, number, pencil, text, hand

    var title: String {
        switch self {
        case .arrow: Localizer.text("Стрелка", "Arrow")
        case .rectangle: Localizer.text("Рамка", "Frame")
        case .highlighter: Localizer.text("Маркер", "Highlighter")
        case .number: Localizer.text("Номер", "Number")
        case .pencil: Localizer.text("Карандаш", "Pencil")
        case .text: Localizer.text("Текст", "Text")
        case .hand: Localizer.text("Рука", "Hand")
        }
    }

    var symbolName: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .highlighter: "highlighter"
        case .number: "1.circle"
        case .pencil: "pencil"
        case .text: "textformat"
        case .hand: "hand.raised"
        }
    }

    var usesFontSize: Bool { self == .text || self == .number }
}

struct MarkupStyle {
    var color: NSColor
    var scale: CGFloat = 1
}

struct ScreenshotMark {
    let tool: MarkupTool
    let start: CGPoint
    var end: CGPoint
    let color: CGColor
    let size: CGFloat
    let number: Int?
    var points: [CGPoint] = []
    var text: ScreenshotText?

    func draw(in context: CGContext, imageBounds: CGRect) {
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(size)

        switch tool {
        case .rectangle:
            context.stroke(CGRect(
                x: min(start.x, end.x), y: min(start.y, end.y),
                width: abs(end.x - start.x), height: abs(end.y - start.y)
            ))
        case .highlighter:
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        case .arrow:
            let dx = end.x - start.x
            let dy = end.y - start.y
            let distance = hypot(dx, dy)
            guard distance > 0 else { return }
            let head = min(distance * 0.48, size * 4)
            let tipBase = CGPoint(x: end.x - dx / distance * head, y: end.y - dy / distance * head)
            let side = CGVector(dx: -dy / distance * head * 0.52, dy: dx / distance * head * 0.52)
            context.move(to: start)
            context.addLine(to: tipBase)
            context.strokePath()
            context.move(to: end)
            context.addLine(to: CGPoint(x: tipBase.x + side.dx, y: tipBase.y + side.dy))
            context.addLine(to: CGPoint(x: tipBase.x - side.dx, y: tipBase.y - side.dy))
            context.closePath()
            context.fillPath()
        case .number:
            if let number { drawNumber(number, in: context, imageBounds: imageBounds) }
        case .pencil:
            guard let first = points.first else { return }
            if points.count == 1 {
                context.fillEllipse(in: CGRect(x: first.x - size / 2, y: first.y - size / 2, width: size, height: size))
            } else {
                context.addLines(between: points)
                context.strokePath()
            }
        case .text:
            text?.draw(in: context)
        case .hand:
            break
        }
    }

    private func drawNumber(_ number: Int, in context: CGContext, imageBounds: CGRect) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let outline = max(1, size * 0.10)
        let halfWidth = glyphBounds.width / 2 + outline
        let halfHeight = glyphBounds.height / 2 + outline
        let x = halfWidth * 2 <= imageBounds.width
            ? min(max(start.x, imageBounds.minX + halfWidth), imageBounds.maxX - halfWidth) : imageBounds.midX
        let y = halfHeight * 2 <= imageBounds.height
            ? min(max(start.y, imageBounds.minY + halfHeight), imageBounds.maxY - halfHeight) : imageBounds.midY
        let origin = CGPoint(x: x - glyphBounds.midX, y: y - glyphBounds.midY)
        let rgb = color.components ?? [0, 0, 0]
        let light = rgb.count >= 3 && (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) > 0.56

        context.saveGState()
        context.textMatrix = .identity
        context.setStrokeColor(CGColor(gray: light ? 0 : 1, alpha: 1))
        context.setLineWidth(outline)
        context.setTextDrawingMode(.stroke)
        context.textPosition = origin
        CTLineDraw(line, context)
        context.setTextDrawingMode(.fill)
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

@MainActor
final class ScreenshotMarkupCanvas: NSView {
    private enum Edit {
        case insert(ScreenshotMark)
        case text(Int, before: ScreenshotText, after: ScreenshotText)
    }

    private enum TextHandle { case body, width, rotation }
    private struct TextDrag {
        let index: Int
        let handle: TextHandle
        let start: CGPoint
        let original: ScreenshotText
        let bounds: CGRect
    }

    private enum TextEntry {
        case new(CGPoint)
        case existing(Int)
    }

    static let defaultColor = NSColor(srgbRed: 0.96, green: 0.20, blue: 0.23, alpha: 1)

    let image: CGImage
    var tool: MarkupTool = .arrow {
        didSet {
            hoveredText = nil
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    private var styles: [MarkupTool: MarkupStyle] = [
        .highlighter: MarkupStyle(color: NSColor(srgbRed: 1, green: 0.86, blue: 0.10, alpha: 1)),
    ]
    var onHistoryChanged: (() -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    var onTextEntry: ((String, CGRect) -> Void)?
    private(set) var marks: [ScreenshotMark] = []
    private var history: [Edit] = []
    private var undone: [Edit] = []
    private var viewport = MarkupViewport()
    private var panStart: CGPoint?
    private var hoveredText: Int?
    private var textDrag: TextDrag?
    private var textEntry: TextEntry?
    private var draft: ScreenshotMark?

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    var zoom: CGFloat { viewport.zoom }
    var style: MarkupStyle { styles[tool] ?? MarkupStyle(color: Self.defaultColor) }

    func setColor(_ color: NSColor) {
        var updated = style
        updated.color = color
        styles[tool] = updated
    }

    func setScale(_ scale: CGFloat) {
        var updated = style
        updated.scale = scale
        styles[tool] = updated
    }

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityLabel(Localizer.text("Разметка снимка", "Screenshot canvas"))
    }

    required init?(coder: NSCoder) { nil }

    private var pixelRect: CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    private var workArea: CGRect { bounds.insetBy(dx: 16, dy: 16) }
    var previewRect: CGRect { viewport.imageRect(in: workArea, image: pixelRect.size) }
    private var previewScale: CGFloat { max(0.001, previewRect.width / pixelRect.width) }

    private var lineWidth: CGFloat {
        max(2, min(18, max(pixelRect.width, pixelRect.height) * 0.004))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        guard let context = NSGraphicsContext.current?.cgContext, !previewRect.isEmpty else { return }
        let rect = previewRect
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / pixelRect.width, y: rect.height / pixelRect.height)
        context.saveGState()
        drawImageAndMarks(in: context, includeDraft: true)
        context.restoreGState()
        if let index = textDrag?.index ?? hoveredText, marks.indices.contains(index), let text = marks[index].text {
            drawTextHandles(text, in: context)
        }
        context.restoreGState()
    }

    func setZoom(_ factor: CGFloat, around location: CGPoint? = nil) {
        let before = zoom
        viewport.setZoom(factor, around: location, in: workArea, image: pixelRect.size)
        guard before != zoom else { return }
        hoveredText = nil
        needsDisplay = true
        onZoomChanged?(zoom)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.shift), textDrag == nil, draft == nil, panStart == nil else {
            super.scrollWheel(with: event)
            return
        }
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        let steps = delta / (event.hasPreciseScrollingDeltas ? 30 : 1)
        let factor = pow(1.13, min(max(steps, -20), 20))
        setZoom(zoom * factor, around: convert(event.locationInWindow, from: nil))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if tool == .hand { addCursorRect(bounds, cursor: .openHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard tool == .text else { return }
        let point = imagePoint(convert(event.locationInWindow, from: nil), clamped: false)
        let index = hitText(point)?.0
        if index != hoveredText { hoveredText = index; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredText = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if tool == .hand || event.modifierFlags.contains(.control) {
            startPanning(at: point)
            return
        }
        if tool == .text {
            beginTextInteraction(at: point, clickCount: event.clickCount)
            return
        }
        guard previewRect.contains(point) else { return }
        let start = imagePoint(point)
        let color = rgbColor(style.color)
        switch tool {
        case .number:
            let next = (marks.reversed().lazy.compactMap(\.number).first ?? 0) + 1
            let size = min(lineWidth * 6 * style.scale, min(pixelRect.width, pixelRect.height) * 0.8)
            addMark(ScreenshotMark(tool: tool, start: start, end: start,
                                   color: color, size: size, number: next))
        case .highlighter:
            draft = ScreenshotMark(tool: tool, start: start, end: start,
                                   color: color.copy(alpha: 0.40) ?? color,
                                   size: lineWidth * 5 * style.scale, number: nil)
        case .arrow, .rectangle, .pencil:
            draft = ScreenshotMark(tool: tool, start: start, end: start,
                                   color: color, size: lineWidth * style.scale, number: nil,
                                   points: tool == .pencil ? [start] : [])
            if tool == .pencil { needsDisplay = true }
        case .text, .hand:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if panStart != nil { pan(to: point); return }
        if let drag = textDrag { updateTextDrag(drag, at: point); return }
        let target = imagePoint(point)
        draft?.end = target
        if draft?.tool == .pencil, draft?.points.last != target { draft?.points.append(target) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if panStart != nil { pan(to: point); stopPanning(); return }
        if let drag = textDrag {
            textDrag = nil
            if let text = marks[drag.index].text,
               text.origin != drag.original.origin || text.width != drag.original.width || text.angle != drag.original.angle {
                record(.text(drag.index, before: drag.original, after: text))
            }
            return
        }
        guard var mark = draft else { return }
        draft = nil
        mark.end = imagePoint(point)
        if mark.tool == .pencil {
            if mark.points.last != mark.end { mark.points.append(mark.end) }
            addMark(mark)
            return
        }
        let dx = abs(mark.end.x - mark.start.x)
        let dy = abs(mark.end.y - mark.start.y)
        let valid = mark.tool == .rectangle ? min(dx, dy) >= lineWidth : hypot(dx, dy) >= lineWidth
        if valid { addMark(mark) }
        needsDisplay = true
    }

    private func addMark(_ mark: ScreenshotMark) {
        marks.append(mark)
        record(.insert(mark))
    }

    private func record(_ edit: Edit) {
        history.append(edit)
        undone.removeAll()
        needsDisplay = true
        onHistoryChanged?()
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { startPanning(at: convert(event.locationInWindow, from: nil)) }
    }

    override func rightMouseDown(with event: NSEvent) {
        // AppKit can route Control-click through the secondary-click handlers.
        if event.modifierFlags.contains(.control) {
            startPanning(at: convert(event.locationInWindow, from: nil))
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard panStart != nil else { super.rightMouseDragged(with: event); return }
        pan(to: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard panStart != nil else { super.rightMouseUp(with: event); return }
        pan(to: convert(event.locationInWindow, from: nil))
        stopPanning()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { pan(to: convert(event.locationInWindow, from: nil)) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { pan(to: convert(event.locationInWindow, from: nil)); stopPanning() }
    }

    private func startPanning(at point: CGPoint) {
        guard zoom > MarkupViewport.minimum, draft == nil, textDrag == nil else { return }
        panStart = point
        hoveredText = nil
        NSCursor.closedHand.set()
        needsDisplay = true
    }

    private func pan(to point: CGPoint) {
        guard let before = panStart else { return }
        viewport.pan(by: CGPoint(x: point.x - before.x, y: point.y - before.y), in: workArea, image: pixelRect.size)
        panStart = point
        needsDisplay = true
    }

    private func stopPanning() {
        guard panStart != nil else { return }
        panStart = nil
        if tool == .hand { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
    }

    private func beginTextInteraction(at point: CGPoint, clickCount: Int) {
        let location = imagePoint(point, clamped: false)
        if let (index, handle) = hitText(location), let text = marks[index].text {
            hoveredText = index
            if handle == .body && clickCount >= 2 {
                textEntry = .existing(index)
                onTextEntry?(text.value, CGRect(x: point.x, y: point.y, width: 1, height: 1))
            } else {
                textDrag = TextDrag(index: index, handle: handle, start: location, original: text, bounds: text.bounds)
            }
        } else if previewRect.contains(point) {
            hoveredText = nil
            textEntry = .new(location)
            onTextEntry?("", CGRect(x: point.x, y: point.y, width: 1, height: 1))
        }
        needsDisplay = true
    }

    func applyText(_ input: String?) {
        defer { textEntry = nil }
        guard let entry = textEntry, let input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch entry {
        case .new(let point):
            let size = min(lineWidth * 6 * style.scale, pixelRect.height * 0.8)
            let width = min(pixelRect.width, max(size * 5, pixelRect.width * 0.28))
            let origin = CGPoint(x: min(point.x, pixelRect.maxX - width), y: point.y)
            let color = rgbColor(style.color)
            var text = ScreenshotText(value: input, origin: origin, width: width, size: size, color: color)
            text.origin.y = min(pixelRect.maxY, max(origin.y, text.bounds.height))
            addMark(ScreenshotMark(tool: .text, start: origin, end: origin, color: color, size: size, number: nil, text: text))
        case .existing(let index):
            guard marks.indices.contains(index), let before = marks[index].text, before.value != input else { return }
            var after = before
            after.value = input
            marks[index].text = after
            record(.text(index, before: before, after: after))
        }
        hoveredText = nil
    }

    private func updateTextDrag(_ drag: TextDrag, at point: CGPoint) {
        let at = imagePoint(point, clamped: false)
        let delta = CGPoint(x: at.x - drag.start.x, y: at.y - drag.start.y)
        var text = drag.original
        switch drag.handle {
        case .body:
            text.origin.x = min(max(drag.original.origin.x + delta.x, 0), pixelRect.maxX - min(text.size, pixelRect.width))
            text.origin.y = min(max(drag.original.origin.y + delta.y, min(text.size, pixelRect.height)), pixelRect.maxY)
        case .width:
            let local = at.applying(text.transform.inverted())
            let start = drag.start.applying(text.transform.inverted())
            text.width = min(max(text.width + local.x - start.x, min(text.minimumWidth, pixelRect.width)), pixelRect.width)
        case .rotation:
            let center = CGPoint(x: drag.bounds.midX, y: drag.bounds.midY)
            let pivot = center.applying(text.transform)
            let before = atan2(drag.start.y - pivot.y, drag.start.x - pivot.x)
            let after = atan2(at.y - pivot.y, at.x - pivot.x)
            text.angle += after - before
            let rotated = center.applying(CGAffineTransform(rotationAngle: text.angle))
            text.origin = CGPoint(x: pivot.x - rotated.x, y: pivot.y - rotated.y)
        }
        marks[drag.index].text = text
        needsDisplay = true
    }

    private func hitText(_ point: CGPoint) -> (Int, TextHandle)? {
        let gap = 16 / previewScale
        let hit = 7 / previewScale
        for index in marks.indices.reversed() {
            guard let text = marks[index].text else { continue }
            let local = point.applying(text.transform.inverted())
            let box = text.bounds
            if hoveredText == index {
                if CGRect(x: box.midX - hit, y: box.maxY - hit,
                          width: hit * 2, height: gap + hit * 2).contains(local) { return (index, .rotation) }
                if hypot(local.x - box.maxX, local.y - box.midY) <= hit { return (index, .width) }
            }
            if box.contains(local) { return (index, .body) }
        }
        return nil
    }

    private func drawTextHandles(_ text: ScreenshotText, in context: CGContext) {
        let box = text.bounds
        let radius = 4 / previewScale
        let gap = 16 / previewScale
        let accent = NSColor.controlAccentColor.cgColor
        context.saveGState()
        context.concatenate(text.transform)
        context.setStrokeColor(accent)
        context.setFillColor(accent)
        context.setLineWidth(1.5 / previewScale)
        context.stroke(box)
        context.move(to: CGPoint(x: box.midX, y: box.maxY))
        context.addLine(to: CGPoint(x: box.midX, y: box.maxY + gap))
        context.strokePath()
        for point in [CGPoint(x: box.maxX, y: box.midY), CGPoint(x: box.midX, y: box.maxY + gap)] {
            context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        }
        context.restoreGState()
    }

    private func rgbColor(_ color: NSColor) -> CGColor {
        (color.usingColorSpace(.sRGB) ?? Self.defaultColor).cgColor
    }

    func undoMark() {
        guard textDrag == nil, let edit = history.popLast() else { return }
        switch edit {
        case .insert: marks.removeLast()
        case .text(let index, let text, _): marks[index].text = text
        }
        undone.append(edit)
        hoveredText = nil
        needsDisplay = true
        onHistoryChanged?()
    }

    func redoMark() {
        guard textDrag == nil, let edit = undone.popLast() else { return }
        switch edit {
        case .insert(let mark): marks.append(mark)
        case .text(let index, _, let text): marks[index].text = text
        }
        history.append(edit)
        hoveredText = nil
        needsDisplay = true
        onHistoryChanged?()
    }

    func pngData() -> Data? {
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        drawImageAndMarks(in: context, includeDraft: false)
        guard let result = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, result, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func imagePoint(_ point: CGPoint, clamped: Bool = true) -> CGPoint {
        let rect = previewRect
        guard !rect.isEmpty else { return .zero }
        let x = (point.x - rect.minX) / rect.width
        let y = (point.y - rect.minY) / rect.height
        if clamped {
            return CGPoint(x: min(max(x, 0), 1) * pixelRect.width, y: min(max(y, 0), 1) * pixelRect.height)
        }
        return CGPoint(x: x * pixelRect.width, y: y * pixelRect.height)
    }

    private func drawImageAndMarks(in context: CGContext, includeDraft: Bool) {
        context.clip(to: pixelRect)
        context.draw(image, in: pixelRect)
        for mark in marks { mark.draw(in: context, imageBounds: pixelRect) }
        if includeDraft { draft?.draw(in: context, imageBounds: pixelRect) }
    }
}
