import SwiftUI
import UIKit
import WebKit

/// The existing KERNL site, plus the native pieces around it.
/// Pages on the KERNL host stay here. Other links open in Safari.
/// StoreKit, Sign in with Apple and the sign-in browser session are not part of the page.
struct WebShellView: UIViewRepresentable {
    @ObservedObject var model: WebModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> KernlShellView {
        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = "KERNL-iOS"
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: KernlBridge.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(context.coordinator, name: "kernl")
        configuration.userContentController = controller

        let webView = KernlWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        // The web view's frame is the safe area, so the scroll view must not add a second inset.
        // position:fixed bars follow the frame, not contentInset, which is why the frame is what matters.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentInset = .zero
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.applyPaper()
        webView.observeTraits()
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        context.coordinator.attach(webView)
        StoreCoordinator.shared.webView = webView
        AuthSessionCoordinator.shared.onCallback = { [weak model] url in
            Task { @MainActor in
                model?.deliver(url)
            }
        }
        model.load = { [weak webView] url in webView?.load(URLRequest(url: url)) }
        model.reload = { [weak webView] in webView?.reload() }

        if let url = KernlConfig.webHost?.appending(path: "app.html") {
            webView.load(URLRequest(url: url))
        } else {
            model.pageFailed("The app is missing its website address.")
        }
        let shell = KernlShellView(webView: webView)
        return shell
    }

    func updateUIView(_ shell: KernlShellView, context: Context) {
        StoreCoordinator.shared.webView = shell.webView
        shell.applyChrome()
        shell.webView.applyPaper()
        shell.setNeedsLayout()
        shell.webView.publishSafeArea()
    }

    static func dismantleUIView(_ shell: KernlShellView, coordinator: Coordinator) {
        shell.webView.configuration.userContentController.removeScriptMessageHandler(forName: "kernl")
        coordinator.invalidate()
    }
}

/// Hosts the web view inside the safe area. A sticky bar is positioned against the web view's
/// frame, so contentInset cannot move it. The frame itself has to stop at the status bar.
/// SwiftUI often gives this view the full screen and a zero safeAreaInsets, so the fit also
/// reads the window and the status-bar frame.
final class KernlShellView: UIView {
    let webView: KernlWebView
    private var topPin: NSLayoutConstraint!
    private var bottomPin: NSLayoutConstraint!
    private var leadingPin: NSLayoutConstraint!
    private var trailingPin: NSLayoutConstraint!
    private var lastLayoutSize = CGSize.zero

    init(webView: KernlWebView) {
        self.webView = webView
        super.init(frame: .zero)
        clipsToBounds = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        topPin = webView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor)
        bottomPin = webView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor)
        leadingPin = webView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor)
        trailingPin = webView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor)
        NSLayoutConstraint.activate([topPin, bottomPin, leadingPin, trailingPin])
        applyChrome()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (view: KernlShellView, _: UITraitCollection) in
            view.applyChrome()
            view.webView.applyPaper()
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let fitted = targetWebFrame()
        updatePins(to: fitted)
        super.layoutSubviews()
        let scroll = webView.scrollView
        scroll.contentInsetAdjustmentBehavior = .never
        if scroll.contentInset != .zero { scroll.contentInset = .zero }
        if scroll.verticalScrollIndicatorInsets != .zero { scroll.verticalScrollIndicatorInsets = .zero }
        if scroll.horizontalScrollIndicatorInsets != .zero { scroll.horizontalScrollIndicatorInsets = .zero }
        webView.publishSafeArea()
        noteLayoutSize()
    }

    /// Where the page is allowed to draw: inside the safe-area guide, and also clear of any
    /// status-bar rect the guide failed to report.
    func targetWebFrame() -> CGRect {
        guard bounds.width > 1, bounds.height > 1 else { return bounds }
        let fitted = bounds.inset(by: obstruction())
        guard fitted.width > 1, fitted.height > 1 else { return bounds }
        return fitted
    }

    private func updatePins(to fitted: CGRect) {
        let guide = safeAreaLayoutGuide.layoutFrame
        let basis = (guide.width > 1 && guide.height > 1) ? guide : bounds
        let top = fitted.minY - basis.minY
        let left = fitted.minX - basis.minX
        let bottom = fitted.maxY - basis.maxY
        let right = fitted.maxX - basis.maxX
        if abs(topPin.constant - top) > 0.5 { topPin.constant = top }
        if abs(leadingPin.constant - left) > 0.5 { leadingPin.constant = left }
        if abs(bottomPin.constant - bottom) > 0.5 { bottomPin.constant = bottom }
        if abs(trailingPin.constant - right) > 0.5 { trailingPin.constant = right }
    }

    private func obstruction() -> UIEdgeInsets {
        var inset = safeAreaInsets
        let guide = safeAreaLayoutGuide.layoutFrame
        if bounds.width > 1, bounds.height > 1, guide.width > 1, guide.height > 1 {
            inset.top = max(inset.top, guide.minY - bounds.minY)
            inset.left = max(inset.left, guide.minX - bounds.minX)
            inset.bottom = max(inset.bottom, bounds.maxY - guide.maxY)
            inset.right = max(inset.right, bounds.maxX - guide.maxX)
        }
        for window in nearbyWindows() {
            let frame = convert(bounds, to: window)
            guard frame.width > 1, frame.height > 1 else { continue }
            let safe = window.safeAreaInsets
            inset.top = max(inset.top, safe.top - frame.minY)
            inset.left = max(inset.left, safe.left - frame.minX)
            inset.bottom = max(inset.bottom, frame.maxY - (window.bounds.height - safe.bottom))
            inset.right = max(inset.right, frame.maxX - (window.bounds.width - safe.right))
            if let bar = window.windowScene?.statusBarManager?.statusBarFrame {
                mergeStatusBar(bar, from: window, into: &inset)
            }
        }
        if KernlConfig.isStaging {
            inset.bottom += 36
        }
        return clamped(inset)
    }

    /// A status bar along the top, or down the right edge on the Duo outer screen.
    private func mergeStatusBar(_ bar: CGRect, from window: UIWindow, into inset: inout UIEdgeInsets) {
        guard bar.width > 1, bar.height > 1, bounds.width > 1, bounds.height > 1 else { return }
        let hit = bounds.intersection(convert(bar, from: window))
        guard !hit.isNull, !hit.isInfinite, hit.width > 1, hit.height > 1 else { return }
        let acrossTheTop = hit.minY <= bounds.minY + 1 && hit.height < bounds.height * 0.45 && hit.width > bounds.width * 0.5
        if acrossTheTop {
            inset.top = max(inset.top, hit.maxY - bounds.minY)
        }
        let sideStrip = hit.width < bounds.width * 0.45
        if sideStrip && hit.maxX >= bounds.maxX - 1 {
            inset.right = max(inset.right, bounds.maxX - hit.minX)
        }
        if sideStrip && hit.minX <= bounds.minX + 1 {
            inset.left = max(inset.left, hit.maxX - bounds.minX)
        }
    }

    private func clamped(_ inset: UIEdgeInsets) -> UIEdgeInsets {
        let maxH = max(0, bounds.height * 0.34)
        let maxW = max(0, bounds.width * 0.34)
        return UIEdgeInsets(
            top: min(max(0, inset.top), maxH),
            left: min(max(0, inset.left), maxW),
            bottom: min(max(0, inset.bottom), maxH),
            right: min(max(0, inset.right), maxW)
        )
    }

    private func nearbyWindows() -> [UIWindow] {
        var list: [UIWindow] = []
        if let window { list.append(window) }
        if let key = window?.windowScene?.keyWindow, key !== window {
            list.append(key)
        }
        return list
    }

    /// The page listens for this when a fold changes which element scrolls.
    private func noteLayoutSize() {
        let size = webView.bounds.size
        let previous = lastLayoutSize
        guard size.width > 1, size.height > 1 else { return }
        lastLayoutSize = size
        guard previous.width > 1 else { return }
        if abs(size.width - previous.width) < 40, abs(size.height - previous.height) < 40 { return }
        webView.evaluateJavaScript("window.dispatchEvent(new Event('kernl-layout'))", completionHandler: nil)
    }

    func applyChrome() {
        let dark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = dark
            ? UIColor(red: 0.082, green: 0.067, blue: 0.165, alpha: 1)
            : UIColor(red: 0.953, green: 0.925, blue: 0.984, alpha: 1)
    }
}

final class KernlWebView: WKWebView {
    private var publishedSafeArea = UIEdgeInsets(top: -1, left: -1, bottom: -1, right: -1)
    private var observingTraits = false

    /// iOS 17 replacement for traitCollectionDidChange. Paper colour follows light and dark.
    func observeTraits() {
        guard !observingTraits else { return }
        observingTraits = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: KernlWebView, _: UITraitCollection) in
            view.applyPaper()
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        publishSafeArea()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        publishSafeArea()
    }

    /// Writes every edge into CSS. WebKit's env(safe-area-inset-*) is sometimes 0 in a
    /// full-bleed web view; the page uses whichever value is larger, so they are not added together.
    func publishSafeArea(force: Bool = false) {
        let insets = resolvedSafeArea()
        guard force || insets != publishedSafeArea else { return }
        publishedSafeArea = insets
        let js = """
        (function(){
          var root = document.documentElement;
          if (!root || !root.style) return;
          root.style.setProperty('--kernl-sat','\(Self.cssPx(insets.top))');
          root.style.setProperty('--kernl-sar','\(Self.cssPx(insets.right))');
          root.style.setProperty('--kernl-sab','\(Self.cssPx(insets.bottom))');
          root.style.setProperty('--kernl-sal','\(Self.cssPx(insets.left))');
        })();
        """
        evaluateJavaScript(js, completionHandler: nil)
    }

    private func resolvedSafeArea() -> UIEdgeInsets {
        let own = safeAreaInsets
        guard let window else { return own }
        let frame = convert(bounds, to: window)
        let windowSafe = window.safeAreaInsets
        let top = max(own.top, windowSafe.top - frame.minY)
        let left = max(own.left, windowSafe.left - frame.minX)
        let bottom = max(own.bottom, frame.maxY - (window.bounds.height - windowSafe.bottom))
        let right = max(own.right, frame.maxX - (window.bounds.width - windowSafe.right))
        return UIEdgeInsets(top: max(0, top), left: max(0, left), bottom: max(0, bottom), right: max(0, right))
    }

    private static func cssPx(_ value: CGFloat) -> String {
        String(format: "%.2fpx", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    func applyPaper() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let colour = dark
            ? UIColor(red: 0.082, green: 0.067, blue: 0.165, alpha: 1)
            : UIColor(red: 0.953, green: 0.925, blue: 0.984, alpha: 1)
        isOpaque = false
        backgroundColor = colour
        scrollView.backgroundColor = colour
    }
}

final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let model: WebModel
    private weak var webView: WKWebView?
    private var progress: NSKeyValueObservation?

    init(model: WebModel) {
        self.model = model
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        progress = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            let value = view.estimatedProgress
            let busy = view.isLoading && value < 0.98
            Task { @MainActor in
                guard let model = self?.model else { return }
                model.progress = value
                // After the first page is up, a history change can leave estimatedProgress
                // below 1 and paint a bar across the home screen. Only the splash uses it.
                model.loading = model.showSplash && busy
            }
        }
    }

    func invalidate() {
        progress?.invalidate()
        progress = nil
    }

    @objc func refresh(_ sender: UIRefreshControl) {
        webView?.reload()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "kernl",
              let body = message.body as? [String: Any],
              let id = body["id"] as? String,
              let name = body["name"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]
        let window = webView?.window
        Task { @MainActor in
            let result = await self.handle(name: name, payload: payload, window: window)
            self.resolve(id: id, result: result)
        }
    }

    @MainActor
    private func handle(name: String, payload: [String: Any], window: UIWindow?) async -> [String: Any] {
        switch name {
        case "chrome":
            let dark = payload["dark"] as? Bool ?? false
            if model.pageIsDark != dark { model.pageIsDark = dark }
            return ["ok": true]
        case "purchase":
            let productId = payload["productId"] as? String ?? ""
            return await StoreCoordinator.shared.purchase(productId: productId)
        case "restore":
            return await StoreCoordinator.shared.restore()
        case "storeInfo":
            return await StoreCoordinator.shared.storeInfo()
        case "appleSignIn":
            return await AppleSignInCoordinator.shared.signIn(from: window ?? webView?.window)
        default:
            return ["ok": false, "error": "The app could not complete that."]
        }
    }

    @MainActor
    private func resolve(id: String, result: [String: Any]) {
        guard let webView,
              JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result),
              let json = String(data: data, encoding: .utf8) else { return }
        let call = "window.__kernlNativeResolve && window.__kernlNativeResolve(\(Self.js(id)), \(json))"
        webView.evaluateJavaScript(call, completionHandler: nil)
    }

    private static func js(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        return "'\(escaped)'"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if url.scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if navigationAction.targetFrame == nil && Self.isAppPage(url) {
            decisionHandler(.cancel)
            webView.load(URLRequest(url: url))
            return
        }
        if url.scheme?.lowercased() == KernlConfig.oauthScheme.lowercased() {
            decisionHandler(.cancel)
            if let page = AuthSessionCoordinator.shared.pageURL(from: url) {
                webView.load(URLRequest(url: page))
            }
            return
        }
        let mainFrame = navigationAction.targetFrame.map(\.isMainFrame) ?? true
        if mainFrame && Self.isSupabaseAuthorize(url) {
            if AuthSessionCoordinator.shared.start(url: url, from: webView.window) {
                decisionHandler(.cancel)
                return
            }
        }
        if mainFrame && !Self.isAppPage(url) {
            decisionHandler(.cancel)
            if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) {
                UIApplication.shared.open(url)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if Self.isAppPage(url) {
            webView.load(URLRequest(url: url))
        } else if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) {
            UIApplication.shared.open(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        (webView as? KernlWebView)?.publishSafeArea(force: true)
        webView.scrollView.refreshControl?.endRefreshing()
        Task { @MainActor in
            model.pageLoaded()
            StoreCoordinator.shared.drainUnfinished()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        note(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        note(error)
    }

    private func note(_ error: Error) {
        webView?.scrollView.refreshControl?.endRefreshing()
        let code = (error as NSError).code
        if code == NSURLErrorCancelled { return }
        Task { @MainActor in
            model.pageFailed("KERNL could not be reached. Check your connection and try again.")
        }
    }

    private static func isAppPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return KernlConfig.allowedPageHosts.contains(host)
    }

    private static func isSupabaseAuthorize(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !KernlConfig.supabaseHost.isEmpty else { return false }
        return host == KernlConfig.supabaseHost && url.path.contains("/auth/v1/authorize")
    }
}
