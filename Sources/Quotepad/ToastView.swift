import Cocoa

/// A short note at the bottom of the panel: an icon, a title and an optional quieter detail,
/// on a frosted pill that fades in and out. It never takes clicks.
@MainActor
final class ToastView: NSView {
    enum Style {
        case success, info, warning

        var symbol: String {
            switch self {
            case .success: "checkmark.circle.fill"
            case .info: "info.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            }
        }

        var color: NSColor {
            switch self {
            case .success: .systemGreen
            case .info: .secondaryLabelColor
            case .warning: .systemOrange
            }
        }
    }

    private static let height: CGFloat = 30
    private static let sidePadding: CGFloat = 12
    private static let iconSize: CGFloat = 13
    private static let gap: CGFloat = 6

    private let background = NSVisualEffectView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            return shadow
        }()

        background.material = .hudWindow
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.height / 2
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.5
        background.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(background)

        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)

        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ title: String, detail: String? = nil, style: Style = .info) {
        icon.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: Self.iconSize, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [style.color])))
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        if let detail, !detail.isEmpty {
            text.append(NSAttributedString(string: "  " + detail, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        label.attributedStringValue = text
        setAccessibilityLabel(text.string)

        hideWork?.cancel()
        fade(to: 1)
        let work = DispatchWorkItem { [weak self] in self?.fade(to: 0) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Centered in `bounds`, `bottom` points above its bottom edge, no wider than the panel allows.
    func place(in bounds: NSRect, bottom: CGFloat) {
        let textWidth = ceil(label.attributedStringValue.size().width) + 4
        let width = min(bounds.width - 32, Self.sidePadding * 2 + Self.iconSize + Self.gap + textWidth)
        frame = NSRect(x: round((bounds.width - width) / 2), y: bottom, width: width, height: Self.height)
        background.frame = self.bounds
        icon.frame = NSRect(x: Self.sidePadding, y: (Self.height - Self.iconSize - 2) / 2,
                            width: Self.iconSize + 2, height: Self.iconSize + 2)
        let labelHeight = label.intrinsicContentSize.height
        let labelX = icon.frame.maxX + Self.gap - 2
        label.frame = NSRect(x: labelX, y: (Self.height - labelHeight) / 2,
                             width: max(0, width - labelX - Self.sidePadding + 2), height: labelHeight)
    }

    private func fade(to alpha: CGFloat) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = alpha > 0 ? 0.15 : 0.3
        animator().alphaValue = alpha
        NSAnimationContext.endGrouping()
    }
}
