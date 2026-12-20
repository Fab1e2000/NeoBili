import SwiftUI
import UIKit

/// 原生透明玻璃菜单按钮（`UIButton.Configuration.clearGlass()` + `UIMenu`）。
///
/// 视觉严格锁定在 32pt 圆形或胶囊，容器维持 48pt 点击热区并将边缘触摸转发给按钮，
/// 使 iOS 26+ 系统能够直接把 32pt 透明玻璃按钮液态变形展开为菜单。
struct PlayerNativeGlassMenuButton: UIViewRepresentable {
    enum Content: Equatable {
        case icon(symbol: String, diameter: CGFloat, symbolSize: CGFloat)
        case capsule(
            title: String,
            fontSize: CGFloat,
            horizontalPadding: CGFloat,
            trailingSymbol: String? = nil,
            trailingSymbolSize: CGFloat = 11
        )
    }

    let content: Content
    let isEnabled: Bool
    let accessibilityLabel: String
    let accessibilityValue: String?
    let accessibilityIdentifier: String
    let preferredElementOrder: UIContextMenuConfiguration.ElementOrder
    let onMenuOpen: () -> Void
    let onMenuClose: () -> Void
    let menuElements: () -> [UIMenuElement]

    init(
        content: Content,
        isEnabled: Bool = true,
        accessibilityLabel: String,
        accessibilityValue: String? = nil,
        accessibilityIdentifier: String,
        preferredElementOrder: UIContextMenuConfiguration.ElementOrder = .automatic,
        onMenuOpen: @escaping () -> Void,
        onMenuClose: @escaping () -> Void = {},
        menuElements: @escaping () -> [UIMenuElement]
    ) {
        self.content = content
        self.isEnabled = isEnabled
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.accessibilityIdentifier = accessibilityIdentifier
        self.preferredElementOrder = preferredElementOrder
        self.onMenuOpen = onMenuOpen
        self.onMenuClose = onMenuClose
        self.menuElements = menuElements
    }

    func makeUIView(context: Context) -> PlayerNativeMenuContainerView {
        PlayerNativeMenuContainerView()
    }

    func updateUIView(_ uiView: PlayerNativeMenuContainerView, context: Context) {
        uiView.update(
            content: content,
            isEnabled: isEnabled,
            accessibilityLabel: accessibilityLabel,
            accessibilityValue: accessibilityValue,
            accessibilityIdentifier: accessibilityIdentifier,
            preferredElementOrder: preferredElementOrder,
            onMenuOpen: onMenuOpen,
            onMenuClose: onMenuClose,
            menuElements: menuElements
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlayerNativeMenuContainerView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 48, height: proposal.height ?? 48)
    }
}

final class PlayerNativeMenuContainerView: UIView {
    let button = PlayerNativeMenuButton(type: .system)
    private var appliedContent: PlayerNativeGlassMenuButton.Content?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        overrideUserInterfaceStyle = .dark

        button.overrideUserInterfaceStyle = .dark
        button.showsMenuAsPrimaryAction = true
        button.clipsToBounds = false
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        content: PlayerNativeGlassMenuButton.Content,
        isEnabled: Bool,
        accessibilityLabel: String,
        accessibilityValue: String?,
        accessibilityIdentifier: String,
        preferredElementOrder: UIContextMenuConfiguration.ElementOrder,
        onMenuOpen: @escaping () -> Void,
        onMenuClose: @escaping () -> Void,
        menuElements: () -> [UIMenuElement]
    ) {
        button.onMenuOpen = onMenuOpen
        button.onMenuClose = onMenuClose
        button.isEnabled = isEnabled
        button.alpha = isEnabled ? 1 : 0.4
        button.preferredMenuElementOrder = preferredElementOrder
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityValue = accessibilityValue
        button.accessibilityIdentifier = accessibilityIdentifier

        if appliedContent != content {
            appliedContent = content
            applyConfiguration(content)
            setNeedsLayout()
        }

        if !button.isMenuPresented {
            button.menu = UIMenu(title: "", children: menuElements())
        }
    }

    private func applyConfiguration(_ content: PlayerNativeGlassMenuButton.Content) {
        var config = UIButton.Configuration.clearGlass()
        config.cornerStyle = .capsule
        config.baseForegroundColor = .white

        switch content {
        case .icon(let symbol, _, let symbolSize):
            config.contentInsets = .zero
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            )
            config.attributedTitle = nil
            button.configuration = config

        case .capsule(let title, let fontSize, let horizontalPadding, let trailingSymbol, let trailingSymbolSize):
            config.contentInsets = NSDirectionalEdgeInsets(
                top: 0,
                leading: horizontalPadding,
                bottom: 0,
                trailing: horizontalPadding
            )
            var titleAttr = AttributedString(title)
            titleAttr.font = AppFont.uiFont(ofSize: fontSize, weight: .semibold)
            titleAttr.foregroundColor = UIColor.white
            config.attributedTitle = titleAttr
            config.titleLineBreakMode = trailingSymbol != nil ? .byTruncatingTail : .byClipping

            if let trailingSymbol {
                config.image = UIImage(
                    systemName: trailingSymbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: trailingSymbolSize, weight: .semibold)
                )
                config.imagePlacement = .trailing
                config.imagePadding = 4
            } else {
                config.image = nil
            }

            button.configuration = config
            button.titleLabel?.numberOfLines = 1
            button.titleLabel?.minimumScaleFactor = trailingSymbol == nil ? 0.7 : 1
            button.titleLabel?.adjustsFontSizeToFitWidth = trailingSymbol == nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content = appliedContent else { return }
        switch content {
        case .icon(_, let diameter, _):
            button.frame = CGRect(
                x: (bounds.width - diameter) / 2,
                y: (bounds.height - diameter) / 2,
                width: diameter,
                height: diameter
            )
        case .capsule:
            let height: CGFloat = 32
            button.frame = CGRect(
                x: 0,
                y: (bounds.height - height) / 2,
                width: bounds.width,
                height: height
            )
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        let hitRect: CGRect
        if case .icon = appliedContent {
            // 圆形按钮左右各留 4pt 扩展热区（与 8pt 按钮间距正好无缝衔接，不抢占相邻按钮）。
            hitRect = CGRect(x: button.frame.minX - 4, y: bounds.minY,
                             width: button.frame.width + 8, height: bounds.height)
        } else {
            hitRect = bounds
        }
        guard hitRect.contains(point) else { return nil }
        return button.isEnabled ? button : nil
    }
}

final class PlayerNativeMenuButton: UIButton {
    var onMenuOpen: (() -> Void)?
    var onMenuClose: (() -> Void)?
    private(set) var isMenuPresented = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let superview {
            return superview.bounds.contains(convert(point, to: superview))
        }
        return super.point(inside: point, with: event)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        isMenuPresented = true
        onMenuOpen?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, isMenuPresented {
            isMenuPresented = false
            onMenuClose?()
        }
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        guard isMenuPresented else { return }
        isMenuPresented = false
        onMenuClose?()
    }
}
