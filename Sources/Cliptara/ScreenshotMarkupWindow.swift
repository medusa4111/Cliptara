import AppKit

@MainActor
final class ScreenshotMarkupWindow: NSWindowController {
    private let screenshot: ScreenshotImage
    private let canvas: ScreenshotMarkupCanvas
    private let status = NSTextField(labelWithString: "")
    private let undo = ScreenshotMarkupWindow.iconButton("arrow.uturn.backward", title: Localizer.text("Отменить", "Undo"))
    private let redo = ScreenshotMarkupWindow.iconButton("arrow.uturn.forward", title: Localizer.text("Повторить", "Redo"))
    private let colorWell = NSColorWell(style: .minimal)
    private let sizeIcon = NSImageView()
    private let sizeSlider = NSSlider()
    private let zoomSlider = NSSlider()
    private let zoomValue = NSTextField(labelWithString: "")
    private var textPopover: NSPopover?

    init(screenshot: ScreenshotImage) {
        self.screenshot = screenshot
        canvas = ScreenshotMarkupCanvas(image: screenshot.image)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = Localizer.text("Разметка скриншота", "Screenshot Markup")
        window.contentMinSize = NSSize(width: 520, height: 320)
        window.collectionBehavior = .moveToActiveSpace

        let allTools = MarkupTool.allCases
        let tools = NSSegmentedControl(labels: allTools.map(\.title), trackingMode: .selectOne,
                                       target: self, action: #selector(selectTool))
        tools.setAccessibilityLabel(Localizer.text("Инструменты разметки", "Markup tools"))
        for tool in allTools {
            let segment = tool.rawValue
            if let icon = NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.title) {
                tools.setLabel("", forSegment: segment)
                tools.setImage(icon, forSegment: segment)
                tools.setWidth(35, forSegment: segment)
            }
            let tip: String
            switch tool {
            case .text: tip = Localizer.text("Текст: клик для ввода, двойной клик для правки", "Text: click to add, double-click to edit")
            case .hand:
                tip = Localizer.text("Рука: перетащить приближённый снимок", "Hand: drag to pan the zoomed image")
                    + "\n" + Localizer.text("Зажать ^(Ctrl) для перетаскивания холста", "Hold ^(Ctrl) to drag the canvas")
            default: tip = tool.title
            }
            tools.setToolTip(tip, forSegment: segment)
        }
        tools.selectedSegment = MarkupTool.arrow.rawValue
        colorWell.supportsAlpha = false
        colorWell.target = self
        colorWell.action = #selector(changeColor)
        sizeSlider.target = self
        sizeSlider.action = #selector(changeSize)
        sizeSlider.isContinuous = true
        refreshStyleControls()

        undo.target = self
        undo.action = #selector(undoMark)
        undo.keyEquivalent = "z"
        undo.keyEquivalentModifierMask = .command
        redo.target = self
        redo.action = #selector(redoMark)
        redo.keyEquivalent = "z"
        redo.keyEquivalentModifierMask = [.command, .shift]
        canvas.onHistoryChanged = { [weak self] in self?.refreshHistory() }
        canvas.onZoomChanged = { [weak self] in self?.refreshZoom($0) }
        canvas.onTextEntry = { [weak self] in self?.openTextEditor($0, at: $1) }
        refreshHistory()

        let toolbar = NSView()
        var previous: NSView?
        var toolbarHeight: CGFloat = 0
        let controls = [tools, colorWell, sizeIcon, sizeSlider, undo, redo] as [NSControl]
        for control in controls {
            control.sizeToFit()
            let size: NSSize
            switch control {
            case sizeSlider: size = NSSize(width: 92, height: 24)
            case sizeIcon: size = NSSize(width: 18, height: 18)
            case colorWell: size = NSSize(width: 32, height: 24)
            default: size = control.frame.size
            }
            toolbarHeight = max(toolbarHeight, size.height)
            control.translatesAutoresizingMaskIntoConstraints = false
            toolbar.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: previous?.trailingAnchor ?? toolbar.leadingAnchor,
                                                 constant: previous == nil ? 0 : 8),
                control.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
                control.widthAnchor.constraint(equalToConstant: size.width),
                control.heightAnchor.constraint(equalToConstant: size.height),
            ])
            previous = control
        }
        // Keep the tool row from collapsing when the canvas uses the remaining height.
        NSLayoutConstraint.activate([
            redo.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: toolbarHeight),
        ])
        let copy = Self.iconButton("doc.on.doc", title: Localizer.text("Копировать", "Copy"))
        copy.target = self
        copy.action = #selector(copyMarkup)
        copy.keyEquivalent = "c"
        copy.keyEquivalentModifierMask = .command
        let save = Self.iconButton("arrow.down.to.line", title: Localizer.text("Сохранить PNG", "Save PNG"))
        save.target = self
        save.action = #selector(saveMarkup)
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        let actions = NSStackView(views: [copy, save])
        actions.orientation = .horizontal
        actions.spacing = 8

        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let zoomTitle = Localizer.text("Масштаб снимка", "Screenshot zoom")
        zoomSlider.minValue = Double(MarkupViewport.minimum * 100)
        zoomSlider.maxValue = Double(MarkupViewport.maximum * 100)
        zoomSlider.isContinuous = true
        zoomSlider.target = self
        zoomSlider.action = #selector(changeZoom)
        zoomSlider.setAccessibilityLabel(zoomTitle)
        zoomSlider.toolTip = zoomTitle + " (100–1000%)"
        zoomValue.alignment = .right
        zoomValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let hintText = Localizer.text("Shift + колесо: масштаб", "Shift + scroll: zoom")
        let hint = NSTextField(labelWithString: hintText)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.toolTip = Localizer.text("Для перемещения используйте «Руку» или среднюю кнопку мыши.",
                                       "To pan, use Hand or the middle mouse button.")
        refreshZoom(canvas.zoom)

        let footer = NSView()
        for item in [actions, status, zoomSlider, zoomValue, hint] {
            item.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(item)
        }
        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 40),
            actions.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            actions.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: actions.trailingAnchor, constant: 12),
            status.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
            status.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            status.trailingAnchor.constraint(lessThanOrEqualTo: zoomSlider.leadingAnchor, constant: -12),
            status.trailingAnchor.constraint(lessThanOrEqualTo: hint.leadingAnchor, constant: -12),
            zoomSlider.widthAnchor.constraint(equalToConstant: 112),
            zoomSlider.trailingAnchor.constraint(equalTo: zoomValue.leadingAnchor, constant: -6),
            zoomSlider.centerYAnchor.constraint(equalTo: zoomValue.centerYAnchor),
            zoomValue.topAnchor.constraint(equalTo: footer.topAnchor, constant: 1),
            zoomValue.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            zoomValue.widthAnchor.constraint(equalToConstant: 47),
            hint.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
        ])

        guard let content = window.contentView else { return }
        for view in [canvas, toolbar, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            toolbar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            canvas.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func present(on screen: NSScreen?) {
        guard let window else { return }
        if let screen {
            let available = screen.visibleFrame
            let minimum = window.minSize
            let width = min(window.frame.width, max(available.width, minimum.width))
            let height = min(window.frame.height, max(available.height, minimum.height))
            let frame = NSRect(x: available.midX - width / 2, y: available.midY - height / 2,
                               width: width, height: height)
            window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
        }
        NSApp.activate()
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }

    private static func iconButton(_ symbolName: String, title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        if let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            button.image = icon
            button.imagePosition = .imageOnly
        }
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    @objc private func selectTool(_ sender: NSSegmentedControl) {
        guard let tool = MarkupTool(rawValue: sender.selectedSegment), canvas.tool != tool else { return }
        if colorWell.isActive { colorWell.deactivate() }
        canvas.tool = tool
        refreshStyleControls()
    }

    @objc private func changeColor() {
        if canvas.tool != .hand { canvas.setColor(colorWell.color) }
    }

    @objc private func changeSize() {
        if canvas.tool != .hand { canvas.setScale(CGFloat(sizeSlider.doubleValue)) }
    }

    private func refreshStyleControls() {
        let isNumber = canvas.tool == .number
        let isText = canvas.tool == .text
        let enabled = canvas.tool != .hand
        colorWell.isEnabled = enabled
        sizeSlider.isEnabled = enabled
        colorWell.color = canvas.style.color
        let colorTitle = isNumber ? Localizer.text("Цвет номера", "Number color")
            : isText ? Localizer.text("Цвет текста", "Text color") : Localizer.text("Цвет линии", "Stroke color")
        colorWell.toolTip = colorTitle
        colorWell.setAccessibilityLabel(colorTitle)

        let sizeTitle = isNumber ? Localizer.text("Размер номера", "Number size")
            : isText ? Localizer.text("Размер текста", "Text size") : Localizer.text("Толщина линии", "Stroke width")
        sizeIcon.image = NSImage(systemSymbolName: canvas.tool.usesFontSize ? "textformat.size" : "lineweight", accessibilityDescription: nil)
        sizeIcon.alphaValue = enabled ? 1 : 0.4
        sizeIcon.toolTip = sizeTitle
        sizeSlider.toolTip = sizeTitle
        sizeSlider.setAccessibilityLabel(sizeTitle)
        sizeSlider.minValue = canvas.tool.usesFontSize ? 0.65 : 0.5
        sizeSlider.maxValue = 2.5
        sizeSlider.doubleValue = Double(canvas.style.scale)
    }

    @objc private func changeZoom() {
        canvas.setZoom(CGFloat(zoomSlider.doubleValue / 100))
    }

    private func refreshZoom(_ factor: CGFloat) {
        zoomSlider.doubleValue = Double(factor * 100)
        zoomValue.stringValue = "\(Int((factor * 100).rounded()))%"
    }

    private func openTextEditor(_ text: String, at rect: CGRect) {
        textPopover?.close()
        guard canvas.window?.isVisible == true else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        let editor = ScreenshotTextEditor(text: text)
        editor.onEdit = { [weak self, weak popover] input in
            self?.canvas.applyText(input)
            popover?.close()
        }
        popover.contentViewController = editor
        textPopover = popover
        popover.show(relativeTo: rect, of: canvas, preferredEdge: .maxY)
    }

    @objc private func undoMark() { canvas.undoMark() }
    @objc private func redoMark() { canvas.redoMark() }

    @objc private func copyMarkup() {
        guard let data = canvas.pngData() else { return reportExportError() }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else { return reportExportError() }
        status.stringValue = Localizer.text("Скопировано в буфер обмена", "Copied to clipboard")
    }

    @objc private func saveMarkup() {
        guard let data = canvas.pngData() else { return reportExportError() }
        do {
            try FileManager.default.createDirectory(at: screenshot.directory, withIntermediateDirectories: true)
            let url = try ScreenshotController.saveNewFile(
                data, basename: screenshot.baseName + "_marked", extension: "png", in: screenshot.directory
            )
            status.stringValue = String(format: Localizer.text("Сохранено: %@", "Saved: %@"), url.lastPathComponent)
        } catch {
            reportExportError(details: error.localizedDescription)
        }
    }

    private func refreshHistory() {
        undo.isEnabled = canvas.canUndo
        redo.isEnabled = canvas.canRedo
    }

    private func reportExportError(details: String? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Localizer.text("Не удалось экспортировать снимок.", "Could not export the screenshot.")
        if let details { alert.informativeText = details }
        if let window { alert.beginSheetModal(for: window) }
    }
}

@MainActor
final class ScreenshotThumbnail: NSObject {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?
    private var onOpen: ((NSScreen?) -> Void)?

    func show(_ screenshot: ScreenshotImage, onOpen: @escaping (NSScreen?) -> Void) {
        dismiss()
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let usable = screen.visibleFrame
        let rect = NSRect(x: usable.maxX - 212, y: usable.minY + 16, width: 196, height: 140)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        let card = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.masksToBounds = true
        panel.contentView = card
        let title = Localizer.text("Открыть разметку", "Open Markup")
        let preview = ThumbnailButton(image: NSImage(cgImage: screenshot.image, size: .zero), target: self, action: #selector(open))
        preview.isBordered = false
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.frame = NSRect(x: 8, y: 30, width: 180, height: 102)
        preview.setAccessibilityLabel(title)
        preview.toolTip = title
        card.addSubview(preview)

        let button = ThumbnailButton(title: title, target: self, action: #selector(open))
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.frame = NSRect(x: 8, y: 5, width: 180, height: 24)
        card.addSubview(button)
        self.onOpen = onOpen
        self.panel = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.close()
        panel = nil
        onOpen = nil
    }

    @objc private func open() {
        let action = onOpen
        let screen = panel?.screen
        dismiss()
        action?(screen)
    }
}

private final class ThumbnailButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
