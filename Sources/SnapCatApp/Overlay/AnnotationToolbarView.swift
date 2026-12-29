import AppKit
import SnapCatCore

final class AnnotationToolbarView: NSView {
    enum Action {
        case tool(AnnotationTool), size(AnnotationSizePreset), color(AnnotationColor)
        case undo, redo, save, cancel, copy
    }

    var onAction: ((Action) -> Void)?
    private(set) var tool: AnnotationTool?
    private(set) var preset: AnnotationSizePreset = .medium
    private(set) var color = AnnotationColor.red
    private let material = NSVisualEffectView()
    private let bar = CapsuleSurface()
    private let attributes = CapsuleSurface()
    private let workspaceNotifications = NSWorkspace.shared.notificationCenter
    private var buttons: [MarkupButton] = []
    private var placement: SnapCatCore.ToolbarPlacement?
    override var isFlipped: Bool { true }

    var obstacles: [CGRect] {
        guard !isHidden, let placement else { return [] }
        return [placement.toolbarFrame, placement.popoverFrame].compactMap { $0 }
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
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            button.symbolConfiguration = .init(pointSize: size, weight: .regular)
            button.imagePosition = .imageOnly
            bar.addSubview(button)
        } else {
            button.frame = CGRect(x: x, y: 14, width: 24, height: 24)
            attributes.addSubview(button)
        }
    }

    @objc private func pressed(_ sender: MarkupButton) {
        onAction?(sender.command)
    }

    @objc private func refreshAppearance() {
        material.isHidden = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        bar.needsDisplay = true
        attributes.needsDisplay = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.removeAllAnimations()
            attributes.layer?.removeAllAnimations()
        }
    }

    func update(_ action: Action? = nil, document: AnnotationDocument) {
        switch action {
        case .tool(let value): tool = value == tool ? nil : value
        case .size(let value): preset = value
        case .color(let value): color = value
        default: break
        }
        for button in buttons {
            switch button.command {
            case .tool(let value): button.selected = value == tool
            case .size(let value):
                button.selected = value == preset
                let description: String = switch tool {
                case .text: "字号 \(Int(value.fontSize)) 磅"
                case .stepNumber: "序号半径 \(Int(value.stepRadius)) 点"
                case .mosaic: "马赛克 \(Int(value.mosaicCellSize)) 点"
                case .blur: "模糊 \(Int(value.blurRadius)) 点"
                default: "线宽 \(Int(value.strokeWidth)) 点"
                }
                button.setAccessibilityLabel(description)
                button.toolTip = description
            case .color(let value):
                button.isHidden = tool?.supportsColor != true
                button.selected = value == color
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

    func isOutputButton(at point: CGPoint) -> Bool {
        guard let button = hitTest(point) as? MarkupButton else { return false }
        switch button.command {
        case .copy, .save: return true
        default: return false
        }
    }

    func position(around selection: CGRect, in screen: CGRect, dragging: Bool = false) {
        let scale = min(1, max(0.1, (screen.width - 20) / 549))
        let expanded = tool != nil && screen.height >= 112
        let width: CGFloat = tool?.supportsColor == true ? 324 : 94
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
            attributes.dividers = tool.supportsColor ? [94] : []
        }
        placement = next
        isHidden = false
        frame = toolbar.union(next.popoverFrame ?? .null)
        bar.frame = toolbar.offsetBy(dx: -frame.minX, dy: -frame.minY)
        bar.bounds = CGRect(x: 0, y: 0, width: 549, height: 46)
        material.frame = bar.frame
        if let pop = next.popoverFrame {
            attributes.frame = pop.insetBy(dx: 0, dy: -8).offsetBy(dx: -frame.minX, dy: -frame.minY)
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
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let workspace = NSWorkspace.shared
        let ink = workspace.accessibilityDisplayShouldIncreaseContrast
            ? SnapCatTokens.secondaryInkNS : SnapCatTokens.hairlineNS
        let fill = hud && !workspace.accessibilityDisplayShouldReduceTransparency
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
