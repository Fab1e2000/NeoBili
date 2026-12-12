@testable import NeoBiliData
@testable import NeoBiliDomain
import SwiftUI
import UIKit
import XCTest
@testable import NeoBili

final class SearchRequestTests: XCTestCase {
    func testSearchRequestIncludesGaiaValidationContext() throws {
        let parameters = SearchRequest.parameters(keyword: "猫 咪", page: 2)
        let headers = SearchRequest.headers(keyword: "猫 咪")

        XCTAssertEqual(parameters["keyword"], "猫 咪")
        XCTAssertEqual(parameters["page"], "2")
        XCTAssertEqual(parameters["page_size"], "20")
        XCTAssertEqual(parameters["platform"], "pc")
        XCTAssertEqual(parameters["search_type"], "video")
        XCTAssertEqual(parameters["web_location"], "1430654")
        XCTAssertEqual(headers["Origin"], "https://search.bilibili.com")

        let referer = try XCTUnwrap(headers["Referer"])
        let components = try XCTUnwrap(URLComponents(string: referer))
        XCTAssertEqual(components.host, "search.bilibili.com")
        XCTAssertEqual(components.queryItems?.first?.value, "猫 咪")
    }

    func testSearchRiskControlPayloadKeepsVoucher() throws {
        let data = Data(#"{"result":null,"v_voucher":"challenge"}"#.utf8)
        let response = try JSONDecoder().decode(SearchResultPage.self, from: data)

        XCTAssertNil(response.result)
        XCTAssertEqual(response.vVoucher, "challenge")
    }

    @MainActor
    func testSearchDismissTransitionKeepsListTopAlignedWithSearchBar() async throws {
        struct Harness: View {
            let model: SearchViewModel
            @State private var focused = false
            @State private var tab = 1
            var body: some View {
                TabView(selection: $tab) {
                    Tab("推荐", systemImage: "house", value: 0) { Color.clear }
                    Tab("搜索", systemImage: "magnifyingglass", value: 1, role: .search) {
                        NavigationStack {
                            SearchPage(viewModel: model, isFocused: $focused, onSubmit: { _ in })
                        }
                        .scrollEdgeEffectHidden(true, for: .bottom)
                        .background { Color(uiColor: .systemBackground).ignoresSafeArea() }
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
                .environment(AccountStore())
                .appTextSize()
            }
        }

        let items = try JSONDecoder().decode([HotSearchItem].self, from: Data(
            ("[" + (1...10).map { #"{"keyword":"热搜\#($0)","show_name":"测试热搜条目 \#($0)"}"# }.joined(separator: ",") + "]").utf8
        ))
        var services = ApplicationServices.live
        services.search = SearchService(hotSearches: { items })
        let suite = "neobili.search.anim.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = SearchHistory(defaults: defaults)
        for kw in ["步天识星", "循环", "阶跃", "柚萌会限", "柚萌"] { history.record(kw) }
        let model = SearchViewModel(services: services, history: history)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: Harness(model: model))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func findScroll(_ root: UIView) -> UICollectionView? {
            if let s = root as? UICollectionView { return s }
            for sub in root.subviews { if let s = findScroll(sub) { return s } }
            return nil
        }
        func locateSearchController(_ vc: UIViewController) -> UISearchController? {
            if let nav = vc as? UINavigationController, let sc = nav.topViewController?.navigationItem.searchController {
                return sc
            }
            for child in vc.children { if let sc = locateSearchController(child) { return sc } }
            return nil
        }

        try await Task.sleep(for: .milliseconds(400))
        let initialScroll = try XCTUnwrap(findScroll(window))
        let settledRestY = initialScroll.convert(CGPoint(x: 0, y: 0), to: window).y

        let sc = locateSearchController(host)
        sc?.searchBar.searchTextField.inputView = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 336))
        sc?.isActive = true
        _ = sc?.searchBar.searchTextField.becomeFirstResponder()
        try await Task.sleep(for: .milliseconds(600))

        // Compute true visual window Y of a layer via presentation() ancestor chain!
        func presentationWindowOrigin(_ target: CALayer) -> CGPoint {
            var pt = CGPoint.zero
            var cur: CALayer? = target
            while let layer = cur, layer !== window.layer {
                let p = layer.presentation() ?? layer
                let superP = layer.superlayer.map { $0.presentation() ?? $0 }
                // point `pt` is in `p`'s bounds coordinates; convert to `superlayer`'s bounds coordinates:
                let originX = p.position.x - p.bounds.width * p.anchorPoint.x
                let originY = p.position.y - p.bounds.height * p.anchorPoint.y
                pt.x = pt.x - p.bounds.origin.x + originX
                pt.y = pt.y - p.bounds.origin.y + originY
                if superP == nil { break }
                cur = layer.superlayer
            }
            return pt
        }

        var trace: [String] = ["settledRestY=\(settledRestY), scActive=\(sc?.isActive ?? false)"]
        func findOuterCancel(_ root: UIView) -> UIControl? {
            if root is UITextField { return nil }
            if let ctrl = root as? UIControl {
                let f = ctrl.convert(ctrl.bounds, to: window)
                if f.minY > 30, f.maxY < 160, f.minX > 320, f.width >= 28 {
                    return ctrl
                }
            }
            for sub in root.subviews { if let found = findOuterCancel(sub) { return found } }
            return nil
        }
        if let cancelBtn = findOuterCancel(window) {
            cancelBtn.sendActions(for: .touchUpInside)
        } else {
            sc?.isActive = false
        }

        var maxPresWinY: CGFloat = -.infinity
        for step in 0...14 {
            if let cv = findScroll(window),
               let first = cv.visibleCells.sorted(by: { $0.frame.minY < $1.frame.minY }).first {
                let presPt = presentationWindowOrigin(first.layer)
                maxPresWinY = max(maxPresWinY, presPt.y)
                trace.append(String(format: "t=%.3fs presWinY=%.1f", Double(step) * 0.035, presPt.y))
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        XCTAssertLessThanOrEqual(maxPresWinY, settledRestY + 4,
                                 "退出搜索框时列表顶部不得向下越界跳变:\n" + trace.joined(separator: "\n"))
    }
}
