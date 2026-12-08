import CoreGraphics

struct MarkupViewport {
    static let minimum: CGFloat = 1
    static let maximum: CGFloat = 10

    private(set) var zoom = minimum
    private var offset = CGPoint.zero

    func imageRect(in area: CGRect, image: CGSize) -> CGRect {
        guard area.width > 0, area.height > 0, image.width > 0, image.height > 0 else { return .zero }
        let scale = min(area.width / image.width, area.height / image.height) * zoom
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let pan = bounded(offset, area: area, size: size)
        return CGRect(x: area.midX - size.width / 2 + pan.x, y: area.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    mutating func setZoom(_ value: CGFloat, around location: CGPoint?, in area: CGRect, image: CGSize) {
        guard value.isFinite else { return }
        let target = min(max(value, Self.minimum), Self.maximum)
        guard target != zoom else { return }
        let before = imageRect(in: area, image: image)
        let center = CGPoint(x: area.midX, y: area.midY)
        let anchor = location.flatMap { before.contains($0) ? $0 : nil } ?? center
        zoom = target
        offset = .zero
        let after = imageRect(in: area, image: image)
        guard !before.isEmpty, !after.isEmpty else { return }
        let x = (anchor.x - before.minX) / before.width
        let y = (anchor.y - before.minY) / before.height
        offset = bounded(CGPoint(x: anchor.x - after.minX - x * after.width,
                                 y: anchor.y - after.minY - y * after.height), area: area, size: after.size)
    }

    mutating func pan(by delta: CGPoint, in area: CGRect, image: CGSize) {
        let rect = imageRect(in: area, image: image)
        let proposed = CGPoint(x: rect.midX - area.midX + delta.x, y: rect.midY - area.midY + delta.y)
        offset = bounded(proposed, area: area, size: rect.size)
    }

    private func bounded(_ point: CGPoint, area: CGRect, size: CGSize) -> CGPoint {
        let x = max(0, (size.width - area.width) / 2)
        let y = max(0, (size.height - area.height) / 2)
        return CGPoint(x: min(max(point.x, -x), x), y: min(max(point.y, -y), y))
    }
}
