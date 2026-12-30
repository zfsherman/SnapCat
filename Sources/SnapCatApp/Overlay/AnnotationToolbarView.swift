import AppKit
import SnapCatCore

final class AnnotationToolbarView: NSView {
    enum Action {
        case tool(AnnotationTool), size(AnnotationSizePreset), color(AnnotationColor)
        case fontSize(CGFloat)
        case undo, redo, save, cancel, copy
    }

    var onAction: ((Action) -> Void)?
    private(set) var tool: AnnotationTool?
    private(set) var preset: AnnotationSizePreset = .medium
    private(set) var color = AnnotationColor.red
    private(set) var fontSize = AnnotationSizePreset.medium.fontSize
    private var displayedFontSize = AnnotationSizePreset.medium.fontSize
    private let decrease = FontSizeButton("−", help: "减小字号")
    private let currentSize = FontSizeButton("20", help: "字体大小", showsChevron: true)
    private let increase = FontSizeButton("+", help: "增大字号")
    private let fontList = CapsuleSurface()
    private var fontRows: [FontSizeButton] = []
    private var fontListFrame: CGRect?
    private var displayBounds = CGRect.zero
    private var attributeTool: AnnotationTool?
    private let material = NSVisualEffectView()
    private let bar = CapsuleSurface()
    private let attributes = CapsuleSurface()
    private let workspaceNotifications = NSWorkspace.shared.notificationCenter
    private var buttons: [MarkupButton] = []
    private var placement: SnapCatCore.ToolbarPlacement?
    override var isFlipped: Bool { true }

    var obstacles: [CGRect] {
        guard !isHidden, let placement else { return [] }
        return [placement.toolbarFrame, placement.popoverFrame, fontListFrame].compactMap { $0 }
    }

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        material.material = .hudWindow
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 23
        material.layer?.masksToBounds = true
        addSubview(material)
        bar.dividers = [324, 415]
        addSubview(bar)
        addSubview(attributes)
        attributes.isHidden = true

        for (i, tool) in AnnotationTool.allCases.enumerated() {
            button(.tool(tool), title: tool.localizedTitle, icon: tool.sfSymbolName, x: 7 + 39 * CGFloat(i))
        }
        button(.undo, title: "撤销", icon: "arrow.uturn.backward", x: 332, size: 16)
        button(.redo, title: "重做", icon: "arrow.uturn.forward", x: 371, size: 16)
        button(.save, title: "保存 PNG", icon: "arrow.down.to.line", x: 423)
        button(.cancel, title: "取消", icon: "xmark", x: 462, size: 16)
        button(.copy, title: "完成并复制", icon: "checkmark", x: 505)

        for preset in AnnotationSizePreset.allCases {
            button(.size(preset), title: ["小", "中", "大"][preset.rawValue], x: 8 + 27 * CGFloat(preset.rawValue))
        }
        for (i, color) in AnnotationColor.palette.enumerated() {
            let name = ["红", "橙", "黄", "绿", "蓝", "紫", "白", "黑"][i]
            button(.color(color), title: "\(name)色 \(color.hex)", x: 103 + 27 * CGFloat(i))
        }
        configureFontControls()
        workspaceNotifications.addObserver(
            self, selector: #selector(refreshAppearance),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        workspaceNotifications.removeObserver(self)
    }

    private func button(_ action: Action, title: String, icon: String? = nil, x: CGFloat, size: CGFloat = 18) {
        let button = MarkupButton(action: action, title: title)
        button.target = self
        button.action = #selector(pressed(_:))
        buttons.append(button)
        if let icon {
            button.frame = CGRect(x: x, y: 6, width: 37, height: 34)
            if case .tool(.text) = action {
                button.image = Self.textIcon
            } else {
                button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
                button.symbolConfiguration = .init(pointSize: size, weight: .regular)
            }
            button.imagePosition = .imageOnly
            bar.addSubview(button)
        } else {
            button.frame = CGRect(x: x, y: 14, width: 24, height: 24)
            attributes.addSubview(button)
        }
    }

    private func configureFontControls() {
        for (button, x, width) in [(decrease, 7, 22), (currentSize, 31, 46), (increase, 79, 22)] {
            button.frame = CGRect(x: x, y: 14, width: width, height: 24)
            button.target = self
            button.action = #selector(fontPressed(_:))
            attributes.addSubview(button)
        }

        // Keep all ten rows in the capture panel, above the frozen display.
        fontList.isHidden = true
        fontList.isCard = true
        addSubview(fontList)
        for (index, size) in AnnotationItem.textFontSizeOptions.enumerated() {
            let row = FontSizeButton(String(Int(size)), help: "\(Int(size)) 磅")
            row.frame = CGRect(x: 4, y: 4 + index * 24, width: 56, height: 24)
            row.target = self
            row.action = #selector(fontPressed(_:))
            fontList.addSubview(row)
            fontRows.append(row)
        }
    }

    @objc private func fontPressed(_ sender: FontSizeButton) {
        if sender === currentSize {
            if !dismissFontList() { showFontList() }
            return
        }
        dismissFontList()
        let sizes = AnnotationItem.textFontSizeOptions
        let size: CGFloat?
        if sender === decrease {
            size = sizes.last { $0 < displayedFontSize }
        } else if sender === increase {
            size = sizes.first { $0 > displayedFontSize }
        } else {
            size = fontRows.firstIndex(of: sender).map { sizes[$0] }
        }
        if let size, size != displayedFontSize { onAction?(.fontSize(size)) }
    }

    private func showFontList() {
        guard let placement, let pop = placement.popoverFrame, attributeTool == .text else { return }
        let bar = placement.toolbarFrame
        let screen = displayBounds
        let barAbovePop = bar.midY <= pop.midY
        let belowTop = max(bar.maxY, pop.maxY) + 6
        let aboveBottom = min(bar.minY, pop.minY) - 6
        let below = screen.maxY - belowTop - 6
        let above = aboveBottom - screen.minY - 6
        let height = CGFloat(8 + fontRows.count * 24)
        let down = barAbovePop ? (below >= height || below >= above) : (above < height && below > above)
        let hardLimit = down ? (screen.maxY - belowTop) : (aboveBottom - screen.minY)
        let available = min(hardLimit, max(1, down ? below : above))
        guard available > 0 else { return }
        let scale = min(1, (screen.width - 12) / 64, available / height)
        guard scale > 0 else { return }
        let center = pop.minX + currentSize.frame.midX * pop.width / attributes.bounds.width
        let width = 64 * scale
        let scaledHeight = min(hardLimit, height * scale)
        let x = min(max(center - width / 2, screen.minX + 6), screen.maxX - width - 6)
        let y = down ? belowTop : aboveBottom - scaledHeight
        fontListFrame = CGRect(x: x, y: y, width: width, height: scaledHeight)
        layoutSurfaces()
        fontList.bounds = CGRect(x: 0, y: 0, width: 64, height: height)
        fontList.isHidden = false
        currentSize.selected = true
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.1
            fontList.layer?.add(fade, forKey: "reveal")
        }
    }

    @discardableResult
    func dismissFontList() -> Bool {
        guard fontListFrame != nil else { return false }
        fontListFrame = nil
        fontList.isHidden = true
        currentSize.selected = false
        layoutSurfaces()
        return true
    }

    // A fixed Latin outline avoids the localized "格式" variant of the system symbol.
    private static let textIcon: NSImage = {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { _ in
            let outline = NSBezierPath()
            outline.move(to: CGPoint(x: 1.5, y: 1))
            outline.line(to: CGPoint(x: 7.6, y: 17))
            outline.line(to: CGPoint(x: 10.4, y: 17))
            outline.line(to: CGPoint(x: 16.5, y: 1))
            outline.line(to: CGPoint(x: 13.7, y: 1))
            outline.line(to: CGPoint(x: 12.2, y: 5.3))
            outline.line(to: CGPoint(x: 5.8, y: 5.3))
            outline.line(to: CGPoint(x: 4.3, y: 1))
            outline.close()
            outline.move(to: CGPoint(x: 6.55, y: 7.45))
            outline.line(to: CGPoint(x: 11.45, y: 7.45))
            outline.line(to: CGPoint(x: 9, y: 14.35))
            outline.close()
            outline.windingRule = .evenOdd
            NSColor.black.setFill()
            outline.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AnnotationTool.text.localizedTitle
        return image
    }()

    @objc private func pressed(_ sender: MarkupButton) {
        dismissFontList()
        onAction?(sender.command)
    }

    @objc private func refreshAppearance() {
        material.isHidden = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        bar.needsDisplay = true
        attributes.needsDisplay = true
        fontList.needsDisplay = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.removeAllAnimations()
            attributes.layer?.removeAllAnimations()
            fontList.layer?.removeAllAnimations()
        }
    }

    func update(_ action: Action? = nil, document: AnnotationDocument, selected: AnnotationItem? = nil) {
        dismissFontList()
        switch action {
        case .fontSize(let value): fontSize = value
        case .tool(let value): tool = value == tool ? nil : value
        case .size(let value): preset = value
        case .color(let value): color = value
        default: break
        }
        // Keep the drawing defaults separate from the item being inspected.
        attributeTool = selected?.tool ?? tool
        let text = attributeTool == .text
        for button in [decrease, currentSize, increase] { button.isHidden = !text }
        if text {
            displayedFontSize = selected?.effectiveFontSize ?? fontSize
            currentSize.title = String(Int(displayedFontSize))
            currentSize.setAccessibilityValue(currentSize.title)
            let sizes = AnnotationItem.textFontSizeOptions
            decrease.isEnabled = sizes.contains { $0 < displayedFontSize }
            increase.isEnabled = sizes.contains { $0 > displayedFontSize }
            for (row, size) in zip(fontRows, sizes) { row.selected = displayedFontSize == size }
        }
        for button in buttons {
            switch button.command {
            case .tool(let value): button.selected = value == tool
            case .size(let value):
                button.isHidden = text
                button.selected = value == (selected?.sizePreset ?? preset)
                let description: String = switch attributeTool {
                case .stepNumber: "序号半径 \(Int(value.stepRadius)) 点"
                case .mosaic: "马赛克 \(Int(value.mosaicCellSize)) 点"
                case .blur: "模糊 \(Int(value.blurRadius)) 点"
                default: "线宽 \(Int(value.strokeWidth)) 点"
                }
                button.setAccessibilityLabel(description)
                button.toolTip = description
            case .color(let value):
                if let index = AnnotationColor.palette.firstIndex(of: value) {
                    button.frame.origin.x = (text ? 117 : 103) + 27 * CGFloat(index)
                }
                button.isHidden = attributeTool?.supportsColor != true
                button.selected = value == (selected?.color ?? color)
            case .undo: button.isEnabled = document.canUndo
            case .redo: button.isEnabled = document.canRedo
            default: break
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, obstacles.contains(where: { $0.contains(point) }) else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func isOutputButton(at point: CGPoint) -> Bool {
        guard let button = hitTest(point) as? MarkupButton else { return false }
        switch button.command {
        case .copy, .save: return true
        default: return false
        }
    }

    func position(around selection: CGRect, in screen: CGRect, dragging: Bool = false) {
        dismissFontList()
        let scale = min(1, max(0.1, (screen.width - 20) / 549))
        let tool = attributeTool
        let expanded = tool != nil && screen.height >= 112
        let width: CGFloat = tool == .text ? 338 : (tool?.supportsColor == true ? 324 : 94)
        let barSize = CGSize(width: 549 * scale, height: 46)
        let popSize = expanded ? CGSize(width: width * scale, height: 36) : nil
        var next = SelectionGeometry.toolbarPlacement(
            selectionRect: selection, toolbarSize: barSize, popoverSize: popSize, displayBounds: screen
        )
        if dragging, let previous = placement {
            // Keep the current edge until release, even when the selection crosses a docking threshold.
            next.edge = previous.edge
            let y: CGFloat = switch previous.edge {
            case .bottom: selection.maxY + 12
            case .top: selection.minY - 58
            case .insideTop: selection.minY + 10
            case .insideBottom: selection.maxY - 56
            }
            let below = previous.edge == .bottom || previous.edge == .insideTop
            let extra: CGFloat = expanded ? 46 : 0
            let low: CGFloat = 10 + (below ? 0 : extra)
            let high = screen.maxY - 56 - (below ? extra : 0)
            next.toolbarFrame.origin.y = min(max(y, low), high)
            next.popoverFrame?.origin.y = next.toolbarFrame.minY + (below ? 56 : -46)
        }

        let old = isHidden ? nil : placement
        let toolbar = next.toolbarFrame
        let previousOrigin = frame.origin
        if let tool, let index = AnnotationTool.allCases.firstIndex(of: tool), expanded {
            let anchor = toolbar.minX + (25.5 + CGFloat(index) * 39) * scale
            let x = min(max(toolbar.minX, anchor - width * scale / 2), toolbar.maxX - width * scale)
            next.popoverFrame?.origin.x = x
            attributes.tipX = (anchor - x) / scale
            attributes.pointsUp = (next.popoverFrame?.minY ?? 0) > toolbar.minY
            attributes.dividers = tool.supportsColor ? [tool == .text ? 108 : 94] : []
        }
        displayBounds = screen
        placement = next
        isHidden = false
        layoutSurfaces()
        if next.popoverFrame != nil {
            attributes.bounds = CGRect(x: 0, y: 0, width: width, height: 52)
            attributes.needsDisplay = true
            attributes.isHidden = false
            if old?.popoverFrame == nil { revealAttributes() }
        } else if !attributes.isHidden, let oldPop = old?.popoverFrame {
            attributes.frame = oldPop.insetBy(dx: 0, dy: -8).offsetBy(dx: -frame.minX, dy: -frame.minY)
            hideAttributes()
        }
        if dragging { layer?.removeAnimation(forKey: "flip") }
        if let old, !dragging, old.edge != next.edge {
            flip(from: previousOrigin)
        }
    }

    private func layoutSurfaces() {
        guard let placement else { return }
        frame = obstacles.reduce(CGRect.null) { $0.union($1) }
        func local(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        bar.frame = local(placement.toolbarFrame)
        bar.bounds = CGRect(x: 0, y: 0, width: 549, height: 46)
        material.frame = bar.frame
        if let pop = placement.popoverFrame { attributes.frame = local(pop.insetBy(dx: 0, dy: -8)) }
        if let fontListFrame { fontList.frame = local(fontListFrame) }
    }

    private func flip(from old: CGPoint) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0, 1]
        fade.keyTimes = [0, 0.4, 1]
        fade.duration = 0.15
        let jump = CAKeyframeAnimation(keyPath: "transform")
        jump.calculationMode = .discrete
        jump.duration = fade.duration
        jump.values = [
            NSValue(caTransform3D: CATransform3DMakeTranslation(old.x - frame.minX, old.y - frame.minY, 0)),
            NSValue(caTransform3D: CATransform3DIdentity)
        ]
        jump.keyTimes = [0, 0.4]
        let group = CAAnimationGroup()
        group.animations = [fade, jump]
        group.duration = 0.15
        layer?.add(group, forKey: "flip")
    }

    private func revealAttributes() {
        guard let layer = attributes.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = layer.presentation()?.opacity ?? 0
        if layer.animation(forKey: "hide") == nil { opacity.fromValue = 0 }
        opacity.toValue = 1
        opacity.duration = reduced ? 0.08 : 0.12
        opacity.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        layer.removeAnimation(forKey: "hide")
        layer.opacity = 1
        layer.add(opacity, forKey: "reveal")
        guard !reduced else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        let omega = 2 * CGFloat.pi / 0.24
        spring.mass = 1
        spring.stiffness = omega * omega
        spring.damping = 2 * omega
        let x = attributes.tipX - attributes.bounds.midX
        let y = attributes.pointsUp ? -attributes.bounds.midY : attributes.bounds.midY
        var transform = CATransform3DMakeTranslation(x, y, 0)
        transform = CATransform3DScale(transform, 0.97, 0.97, 1)
        spring.fromValue = NSValue(caTransform3D: CATransform3DTranslate(transform, -x, -y, 0))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "expand")
    }

    private func hideAttributes() {
        guard let layer = attributes.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.09
        layer.removeAllAnimations()
        layer.opacity = 0
        layer.add(fade, forKey: "hide")
        DispatchQueue.main.asyncAfter(deadline: .now() + fade.duration) { [weak self] in
            guard let self, self.placement?.popoverFrame == nil else { return }
            self.attributes.isHidden = true
        }
    }
}

private final class CapsuleSurface: NSView {
    var dividers: [CGFloat] = []
    var tipX: CGFloat = 0
    var pointsUp = true
    var isCard = false
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        layer?.shadowOpacity = 0.18
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let hud = tipX == 0
        let rect = hud ? bounds : bounds.insetBy(dx: 0, dy: 8)
        let radius = isCard ? 10 : rect.height / 2
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let workspace = NSWorkspace.shared
        let ink = workspace.accessibilityDisplayShouldIncreaseContrast
            ? SnapCatTokens.secondaryInkNS : SnapCatTokens.hairlineNS
        let fill = hud && !isCard && !workspace.accessibilityDisplayShouldReduceTransparency
            ? SnapCatTokens.hudSurfaceNS : SnapCatTokens.surfaceNS
        fill.setFill()
        path.fill()
        ink.setStroke()
        path.lineWidth = pixel * 2
        path.stroke()
        if !hud {
            let triangle = NSBezierPath()
            let base = pointsUp ? rect.minY + pixel : rect.maxY - pixel
            triangle.move(to: CGPoint(x: tipX - 8, y: base))
            triangle.line(to: CGPoint(x: tipX, y: pointsUp ? 0 : bounds.maxY))
            triangle.line(to: CGPoint(x: tipX + 8, y: base))
            triangle.fill()
            triangle.lineWidth = pixel
            triangle.stroke()
        }
        ink.setFill()
        for x in dividers {
            NSRect(x: x, y: bounds.midY - 10, width: pixel, height: 20).fill()
        }
    }
}

private final class FontSizeButton: NSButton {
    private static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private static let chevronConfig = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)
    private let showsChevron: Bool
    private var hovered = false
    var selected = false {
        didSet {
            contentTintColor = selected ? SnapCatTokens.toolSelectedInkNS : SnapCatTokens.primaryInkNS
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }

    init(_ title: String, help: String, showsChevron: Bool = false) {
        self.showsChevron = showsChevron
        super.init(frame: .zero)
        self.title = title
        toolTip = help
        setAccessibilityLabel(help)
        refusesFirstResponder = true
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        font = Self.labelFont
        contentTintColor = SnapCatTokens.primaryInkNS
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if selected {
            SnapCatTokens.toolSelectedSurfaceNS.setFill()
            path.fill()
        }
        if isEnabled && (hovered || isHighlighted) {
            SnapCatTokens.primaryInkNS.withAlphaComponent(isHighlighted ? 0.16 : 0.07).setFill()
            path.fill()
        }
        guard showsChevron else {
            super.draw(dirtyRect)
            return
        }
        let baseTint = selected ? SnapCatTokens.toolSelectedInkNS : SnapCatTokens.primaryInkNS
        let tint = isEnabled ? baseTint : baseTint.withAlphaComponent(0.38)
        let label = NSAttributedString(
            string: title,
            attributes: [.font: Self.labelFont, .foregroundColor: tint]
        )
        let textSize = label.size()
        let config = Self.chevronConfig.applying(.init(paletteColors: [tint]))
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        let iconSize = chevron?.size ?? .zero
        let gap: CGFloat = chevron == nil ? 0 : 3.5
        let totalWidth = textSize.width + gap + iconSize.width
        let startX = (bounds.width - totalWidth) / 2
        // Center digits optically on cap-height midline and align chevron on the exact same vertical center.
        let textY = bounds.midY - (Self.labelFont.ascender - Self.labelFont.capHeight / 2)
        label.draw(at: CGPoint(x: startX, y: textY))
        if let chevron {
            let iconRect = CGRect(
                x: startX + textSize.width + gap,
                y: bounds.midY - iconSize.height / 2 + 0.5,
                width: iconSize.width,
                height: iconSize.height
            )
            chevron.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

private final class MarkupButton: NSButton {
    let command: AnnotationToolbarView.Action
    private var hovered = false
    var selected = false {
        didSet {
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }

    init(action: AnnotationToolbarView.Action, title: String) {
        command = action
        super.init(frame: .zero)
        switch action {
        case .size, .color: refusesFirstResponder = true
        default: break
        }
        self.title = ""
        toolTip = title
        setAccessibilityLabel(title)
        setAccessibilityHelp(title)
        isBordered = false
        (cell as? NSButtonCell)?.highlightsBy = []
        focusRingType = .exterior
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        func circle(_ diameter: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: bounds.insetBy(dx: (bounds.width - diameter) / 2, dy: (bounds.height - diameter) / 2))
        }
        if isEnabled && (hovered || isHighlighted) {
            SnapCatTokens.primaryInkNS.withAlphaComponent(isHighlighted ? 0.16 : 0.07).setFill()
            circle(bounds.height).fill()
        }
        let diameter: CGFloat
        switch command {
        case .color(let value):
            diameter = 16
            let swatch = circle(diameter)
            NSColor(cgColor: value.cgColor)?.setFill()
            swatch.fill()
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rim = dark && value == .black ? NSColor.white.withAlphaComponent(0.76)
                : NSColor.gray.withAlphaComponent(value == .white ? 0.8 : 0.32)
            rim.setStroke()
            let outline = circle(diameter + pixel)
            outline.lineWidth = pixel
            outline.stroke()
        case .size(let value):
            diameter = [6, 10, 14][value.rawValue]
            SnapCatTokens.primaryInkNS.setFill()
            circle(diameter).fill()
        default:
            let confirm: Bool
            if case .copy = command { confirm = true } else { confirm = false }
            if confirm || selected {
                (confirm ? SnapCatTokens.accentPrimaryNS : SnapCatTokens.toolSelectedSurfaceNS).setFill()
                circle(34).fill()
            }
            let tint = confirm ? NSColor.white : (selected ? SnapCatTokens.toolSelectedInkNS : SnapCatTokens.primaryInkNS)
            if contentTintColor != tint { contentTintColor = tint }
            super.draw(dirtyRect)
            return
        }
        if selected {
            SnapCatTokens.toolSelectedInkNS.setStroke()
            let ring = circle(diameter + 6)
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}
