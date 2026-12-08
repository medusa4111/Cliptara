import AppKit
import CoreText

struct ScreenshotText {
    var value: String
    var origin: CGPoint
    var width: CGFloat
    var angle: CGFloat = 0
    let size: CGFloat
    let color: CGColor

    var minimumWidth: CGFloat { max(24, size * 2) }

    private var framesetter: CTFramesetter {
        CTFramesetterCreateWithAttributedString(NSAttributedString(string: value, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]))
    }

    var bounds: CGRect { bounds(using: framesetter) }
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle)
    }

    private func bounds(using framesetter: CTFramesetter) -> CGRect {
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil
        )
        let height = ceil(max(size * 1.3, suggested.height + 2))
        return CGRect(x: 0, y: -height, width: width, height: height)
    }

    func draw(in context: CGContext) {
        let framesetter = framesetter
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: bounds(using: framesetter), transform: nil), nil)
        context.saveGState()
        context.concatenate(transform)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}

@MainActor
final class ScreenshotTextEditor: NSViewController {
    private let input: NSTextView
    private let initialText: String
    var onEdit: ((String?) -> Void)?

    init(text: String) {
        initialText = text
        input = NSTextView(frame: .zero)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 190))
        view = content
        preferredContentSize = content.frame.size
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = input
        input.frame = NSRect(origin: .zero, size: NSSize(width: 336, height: 126))
        input.autoresizingMask = [.width]
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.textContainer?.containerSize = NSSize(width: CGFloat(336), height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.isRichText = false
        input.allowsUndo = true
        input.font = .systemFont(ofSize: 14)
        input.string = initialText
        input.setAccessibilityLabel(MarkupTool.text.title)
        let cancel = NSButton(title: Localizer.text("Отмена", "Cancel"), target: self, action: #selector(cancelEdit))
        cancel.keyEquivalent = "\u{1b}"
        let done = NSButton(title: Localizer.text("Готово", "Done"), target: self, action: #selector(finishEdit))
        done.keyEquivalent = "\r"
        done.keyEquivalentModifierMask = .command
        done.toolTip = Localizer.text("Применить текст (⌘↩)", "Apply text (⌘↩)")
        let buttons = NSStackView(views: [cancel, done])
        buttons.spacing = 8
        for item in [scroll, buttons] {
            item.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(item)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
    }

    @objc private func finishEdit() { onEdit?(input.string) }
    @objc private func cancelEdit() { onEdit?(nil) }
}
