import NeoBiliDomain
import SwiftUI
import UIKit

/// 多选圆圈在卡面外独立响应，预览和按下高亮都沿着视频卡本身。
struct LibraryVideoCardButton<ID: Hashable, Label: View>: View {
    @Environment(\.appThemeColor) private var themeColor
    let id: ID
    let registry: ResolvedMenuRegistry<ID>
    let isSelecting: Bool
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 0) {
            if isSelecting {
                Button(action: action) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.app(.title2))
                        .foregroundStyle(isSelected ? themeColor : .secondary)
                        .frame(maxHeight: .infinity)
                        .padding(.trailing, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }

            Button(action: action) {
                label()
                    .videoPickerSelection(isSelecting && isSelected)
            }
            .buttonStyle(CardPressStyle(cornerRadius: VideoListCardLayout.cardCornerRadius))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .background { ResolvedMenuMarker(id: id, registry: registry) }
        }
    }
}

@MainActor
final class ResolvedMenuRegistry<ID: Hashable> {
    private var markers: [ObjectIdentifier: ResolvedMenuMarkerView<ID>] = [:]
    var menu: (ID) -> UIMenu = { _ in UIMenu() }

    func action(
        _ title: String.LocalizationValue, systemImage: String, destructive: Bool = false, enabled: Bool = true,
        id: ID, perform: @escaping (ID) -> Void
    ) -> UIAction {
        var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
        if !enabled { attributes.insert(.disabled) }
        return UIAction(title: String(localized: title), image: UIImage(systemName: systemImage), attributes: attributes) { _ in
            perform(id)
        }
    }

    func track(_ marker: ResolvedMenuMarkerView<ID>) { markers[ObjectIdentifier(marker)] = marker }
    func untrack(_ marker: ResolvedMenuMarkerView<ID>) { markers.removeValue(forKey: ObjectIdentifier(marker)) }

    func marker(at point: CGPoint, in scroll: UIView) -> ResolvedMenuMarkerView<ID>? {
        guard scroll.bounds.contains(point) else { return nil }
        return markers.values.first { marker in
            guard marker.window != nil, marker.isDescendant(of: scroll) else { return false }
            let local = marker.convert(point, from: scroll)
            return marker.bounds.contains(local) && marker.cardPath.contains(local)
        }
    }

    fileprivate func marker(id: ID, in scroll: UIView) -> ResolvedMenuMarkerView<ID>? {
        markers.values.first { $0.id == id && $0.window != nil && $0.isDescendant(of: scroll) }
    }
}

final class ResolvedMenuMarkerView<ID: Hashable>: UIView {
    var id: ID?
    weak var registry: ResolvedMenuRegistry<ID>?

    var cornerRadius = VideoListCardLayout.cardCornerRadius
    var previewBackground: UIColor = .secondarySystemGroupedBackground

    var makeDarkPreview: (() -> UIView)?

    var cardPath: UIBezierPath {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return UIBezierPath(cgPath: shape.path(in: bounds).cgPath)
    }
}

struct ResolvedMenuMarker<ID: Hashable>: UIViewRepresentable {
    var id: ID
    var registry: ResolvedMenuRegistry<ID>

    var cornerRadius = VideoListCardLayout.cardCornerRadius
    var previewBackground: UIColor = .secondarySystemGroupedBackground

    var darkPreview: ((EnvironmentValues) -> UIView)?

    func makeUIView(context: Context) -> ResolvedMenuMarkerView<ID> {
        let view = ResolvedMenuMarkerView<ID>()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ uiView: ResolvedMenuMarkerView<ID>, context: Context) {
        uiView.id = id
        if uiView.registry !== registry { uiView.registry?.untrack(uiView) }
        uiView.cornerRadius = cornerRadius
        uiView.previewBackground = previewBackground
        uiView.makeDarkPreview = darkPreview.map { make in
            let values = context.environment
            return { make(values) }
        }
        uiView.registry = registry
        registry.track(uiView)
    }

    static func dismantleUIView(_ uiView: ResolvedMenuMarkerView<ID>, coordinator: ()) {
        uiView.registry?.untrack(uiView)
        uiView.registry = nil
    }
}

struct ResolvedMenuInstaller<ID: Hashable>: UIViewRepresentable {
    var registry: ResolvedMenuRegistry<ID>
    var menu: (ID) -> UIMenu

    func makeCoordinator() -> Coordinator { Coordinator(registry: registry) }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) {
        registry.menu = menu
        context.coordinator.registry = registry
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: Host, coordinator: Coordinator) {
        coordinator.detach()
        uiView.coordinator = nil
    }

    final class Host: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); attachIfNeeded() }
        override func layoutSubviews() { super.layoutSubviews(); attachIfNeeded() }
        func attachIfNeeded() { coordinator?.attach(from: self) }
    }

    @MainActor
    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var registry: ResolvedMenuRegistry<ID>
        private lazy var interaction = UIContextMenuInteraction(delegate: self)
        private weak var observedWindow: UIWindow?
        private weak var observedPress: StationaryLongPress?

        init(registry: ResolvedMenuRegistry<ID>) {
            self.registry = registry
            super.init()
        }

        func attach(from view: UIView) {
            guard let scroll = view.enclosingScrollView(), let window = view.window else {
                if view.enclosingScrollView() == nil {
                    interaction.view?.removeInteraction(interaction)
                }
                detachWindowPress()
                return
            }
            if interaction.view !== scroll {
                interaction.view?.removeInteraction(interaction)
                scroll.addInteraction(interaction)
            }
            guard observedWindow !== window || observedPress?.view !== window else { return }
            detachWindowPress()
            observedPress = WindowStationaryLongPressPool.acquire(for: window, owner: self)
            observedWindow = window
        }

        func detach() {
            interaction.view?.removeInteraction(interaction)
            detachWindowPress()
        }

        private func detachWindowPress() {
            if let observedWindow {
                WindowStationaryLongPressPool.release(from: observedWindow, owner: self)
            }
            observedPress = nil
            observedWindow = nil
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let scroll = interaction.view, let window = scroll.window else { return nil }
            // 快速切换卡片时，UIKit 可能仍传来旧菜单的位置。只读取这次仍按着的手指。
            let point = if let press = observedPress, press.numberOfTouches > 0, press.view === window {
                press.location(in: scroll)
            } else {
                location
            }
            guard let id = registry.marker(at: point, in: scroll)?.id else { return nil }
            let token = ResolvedMenuToken(id: id)
            return UIContextMenuConfiguration(identifier: token, previewProvider: nil) { [registry] _ in
                registry.menu(id)
            }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            preview(for: configuration, in: interaction.view)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            preview(for: configuration, in: interaction.view)
        }

        private func preview(for configuration: UIContextMenuConfiguration, in scroll: UIView?) -> UITargetedPreview? {
            guard let scroll, scroll.window != nil, let token = configuration.identifier as? ResolvedMenuToken<ID>,
                  let marker = registry.marker(id: token.id, in: scroll) else { return nil }
            let rect = marker.convert(marker.bounds, to: scroll)
            let target = UIPreviewTarget(container: scroll, center: CGPoint(x: rect.midX, y: rect.midY))
            if let preview = token.preview {
                return preview.retargetedPreview(with: target)
            }
            // SwiftUI 卡面和透明标记可能不在同一层。只截取标记覆盖的内容，卡间距和勾选框留在原位。
            let snapshot: UIView
            if marker.traitCollection.userInterfaceStyle == .dark, let make = marker.makeDarkPreview {
                snapshot = make()
                snapshot.overrideUserInterfaceStyle = .dark
                snapshot.traitOverrides.userInterfaceLevel = .elevated
                snapshot.frame = marker.bounds
                snapshot.layoutIfNeeded()
            } else {
                guard let captured = scroll.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero)
                else { return nil }
                snapshot = captured
            }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = marker.previewBackground
            parameters.visiblePath = marker.cardPath
            let preview = UITargetedPreview(view: snapshot, parameters: parameters, target: target)
            token.preview = preview
            return preview
        }
    }
}

private final class ResolvedMenuToken<ID: Hashable>: NSObject, NSCopying {
    let id: ID
    @MainActor var preview: UITargetedPreview?
    init(id: ID) { self.id = id }
    func copy(with zone: NSZone? = nil) -> Any { self }
}

/// 系统预览手势不能取消这次长按，否则第二下落点登记不上。
final class StationaryLongPress: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        minimumPressDuration = 0.25
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// 每个 `UIWindow` 全局最多只挂载一个共享的 `StationaryLongPress`，并在最后一个列表宿主离窗时自动卸载，
/// 彻底避免多列表常驻或页面进出导致 `UIWindow.gestureRecognizers` 无限叠手势。
@MainActor
enum WindowStationaryLongPressPool {
    @MainActor
    private final class Entry {
        weak var window: UIWindow?
        let recognizer: StationaryLongPress
        let owners = NSHashTable<AnyObject>.weakObjects()

        init(window: UIWindow) {
            self.window = window
            self.recognizer = StationaryLongPress(target: nil, action: nil)
        }
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func acquire(for window: UIWindow, owner: AnyObject) -> StationaryLongPress {
        pruneStaleEntries()
        let key = ObjectIdentifier(window)
        let entry: Entry
        if let existing = entries[key], existing.window === window {
            entry = existing
        } else {
            let created = Entry(window: window)
            entries[key] = created
            entry = created
        }
        entry.owners.add(owner)
        if entry.recognizer.view !== window {
            entry.recognizer.view?.removeGestureRecognizer(entry.recognizer)
            window.addGestureRecognizer(entry.recognizer)
        }
        return entry.recognizer
    }

    static func release(from window: UIWindow, owner: AnyObject) {
        let key = ObjectIdentifier(window)
        guard let entry = entries[key] else { return }
        entry.owners.remove(owner)
        if entry.owners.allObjects.isEmpty || entry.window == nil {
            entry.recognizer.view?.removeGestureRecognizer(entry.recognizer)
            entries.removeValue(forKey: key)
        }
        pruneStaleEntries()
    }

    static func recognizerCount(on window: UIWindow) -> Int {
        window.gestureRecognizers?.filter { $0 is StationaryLongPress }.count ?? 0
    }

    private static func pruneStaleEntries() {
        for (key, entry) in entries where entry.window == nil || entry.owners.allObjects.isEmpty {
            entry.recognizer.view?.removeGestureRecognizer(entry.recognizer)
            entries.removeValue(forKey: key)
        }
    }
}

private extension UIView {
    func enclosingScrollView() -> UIScrollView? {
        sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? UIScrollView }.first
    }
}
