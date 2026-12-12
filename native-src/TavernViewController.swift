import UIKit
import WebKit
import UniformTypeIdentifiers

/**
 * 酒馆主视图控制器 (TavernViewController)
 *
 * 核心调度器：
 * 1. 管理双层 WebView (Capacitor 控制台 vs 全屏 SillyTavern 交互)；
 * 2. 调度 prefersStatusBarHidden 实现进入酒馆时系统状态栏优雅淡出；
 * 3. 挂载变色龙 Scrim 遮罩顶栏与 IslandHardwareRadar 避让雷达；
 * 4. 挂载流光指引 ShimmerHintView 并绑定左右滑动返回手势；
 * 5. 挂载 WKUIDelegate 实现 Native 对话框映射与原生文件选择器支持。
 */
public class TavernViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate, UIDocumentPickerDelegate {

    public static let shared = TavernViewController()

    // 双层视图
    public private(set) var consoleWebView: WKWebView?
    public private(set) var tavernWebView: WKWebView?

    public func evaluateConsoleJavaScript(_ js: String, completion: ((Any?, Error?) -> Void)? = nil) {
        DispatchQueue.main.async {
            self.consoleWebView?.evaluateJavaScript(js, completionHandler: completion)
        }
    }

    public func evaluateTavernJavaScript(_ js: String, completion: ((Any?, Error?) -> Void)? = nil) {
        DispatchQueue.main.async {
            self.tavernWebView?.evaluateJavaScript(js, completionHandler: completion)
        }
    }

    // 沉浸顶栏与底栏交互 (对齐 Android TopScrimBar + 底部安全区衬垫)
    public private(set) var topScrimBar = TopScrimBarView()
    public private(set) var bottomScrimBar = UIView()
    private var chameleonEngine: ChameleonEngine?
    private var shimmerHint: ShimmerHintView?
    public private(set) var fixedStatusBarHeight: CGFloat = 0
    public private(set) var fixedBottomSafeInset: CGFloat = 0
    public private(set) var currentKeyboardHeight: CGFloat = 0

    // 状态
    public private(set) var isTavernActive = false
    private var currentTavernUrl: URL?
    private var startupNavigation: WKNavigation?
    private var startupRetry: DispatchWorkItem?
    private var startupAttempts = 0
    private var navigationGeneration: UInt64 = 0
    private var credentialOrigin: URL?
    private var credentials: URLCredential?
    private var pullRefreshControl: UIRefreshControl?
    private var pullToRefreshEnabled = false

    public struct RenderSettings {
        public var immersiveColor: Bool
        public var colorExtractionMode: String // "realtime" | "once"
        public var clickEffect: Bool

        public init(immersiveColor: Bool = true, colorExtractionMode: String = "realtime", clickEffect: Bool = true) {
            self.immersiveColor = immersiveColor
            self.colorExtractionMode = (colorExtractionMode == "once") ? "once" : "realtime"
            self.clickEffect = immersiveColor && clickEffect
        }
    }

    private var hasSampledOnce = false

    public var renderSettings: RenderSettings {
        get {
            let ud = UserDefaults.standard
            let immersive = ud.object(forKey: "sc_immersive_color") != nil ? ud.bool(forKey: "sc_immersive_color") : true
            let mode = ud.string(forKey: "sc_color_extraction_mode") ?? "realtime"
            let click = ud.object(forKey: "sc_click_effect") != nil ? ud.bool(forKey: "sc_click_effect") : true
            return RenderSettings(immersiveColor: immersive, colorExtractionMode: mode, clickEffect: click)
        }
        set {
            let ud = UserDefaults.standard
            let safeMode = (newValue.colorExtractionMode == "once") ? "once" : "realtime"
            let safeClick = newValue.immersiveColor && newValue.clickEffect
            ud.set(newValue.immersiveColor, forKey: "sc_immersive_color")
            ud.set(safeMode, forKey: "sc_color_extraction_mode")
            ud.set(safeClick, forKey: "sc_click_effect")
            applyRenderSettings(newValue)
        }
    }

    public func applyRenderSettings(_ settings: RenderSettings) {
        if !settings.immersiveColor {
            chameleonEngine?.stopPolling()
            let fallback = UIColor(red: 30.0/255.0, green: 30.0/255.0, blue: 30.0/255.0, alpha: 1.0)
            topScrimBar.setColor(fallback, animated: false)
            bottomScrimBar.backgroundColor = fallback
            view.backgroundColor = fallback
            shimmerHint?.updateTone(isDarkScrim: true)
        } else {
            if isTavernActive {
                startChameleon()
            }
        }
    }

    public override var prefersStatusBarHidden: Bool {
        return isTavernActive
    }

    public override var prefersHomeIndicatorAutoHidden: Bool {
        return isTavernActive
    }

    public override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        return .fade
    }

    public override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    public override var childForStatusBarHidden: UIViewController? {
        return nil
    }

    public override var childForStatusBarStyle: UIViewController? {
        return nil
    }

    public func setStatusBarHidden(_ hidden: Bool, animated: Bool = true) {
        self.isTavernActive = hidden
        if animated {
            UIView.animate(withDuration: 0.25) {
                self.setNeedsStatusBarAppearanceUpdate()
                self.setNeedsUpdateOfHomeIndicatorAutoHidden()
            }
        } else {
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 15/255.0, green: 17/255.0, blue: 23/255.0, alpha: 1.0)
        setupTavernWebView()
        setupTopScrimBar()
        setupBottomScrimBar()

        // 注册键盘位置变化与系统内存警告通知
        NotificationCenter.default.addObserver(self, selector: #selector(handleKeyboardNotification(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleMemoryWarningNotification(_:)), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public func registerConsoleWebView(_ webView: WKWebView) {
        self.consoleWebView = webView
        webView.isOpaque = false
        webView.backgroundColor = UIColor.clear
        webView.scrollView.backgroundColor = UIColor.clear
        view.insertSubview(webView, at: 0)
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    private func setupTavernWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        // 注入 iOS 底部安全区微调样式，使 #send_form 底部自然留出 12pt 缓冲空间，背景 100% 满版贴底延展
        let safeAreaCss = """
        (function() {
            var css = '#send_form { padding-bottom: max(12px, env(safe-area-inset-bottom, 12px)) !important; box-sizing: border-box !important; }';
            var head = document.head || document.getElementsByTagName('head')[0];
            if (head) {
                var style = document.createElement('style');
                style.id = 'sillyclient-ios-bottom-safe-area';
                style.textContent = css;
                head.appendChild(style);
            }
        })();
        """
        let userScript = WKUserScript(source: safeAreaCss, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)

        let wv = WKWebView(frame: view.bounds, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 19/255.0, green: 21/255.0, blue: 27/255.0, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 19/255.0, green: 21/255.0, blue: 27/255.0, alpha: 1.0)
        wv.alpha = 0.0
        wv.isHidden = true
        view.addSubview(wv)
        self.tavernWebView = wv
        _ = setPullToRefresh(pullToRefreshEnabled)

        self.chameleonEngine = ChameleonEngine(webView: wv)

        // 绑定触控抬手变色龙采样
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTavernTap))
        tapGesture.delegate = self
        wv.addGestureRecognizer(tapGesture)
    }

    private func setupTopScrimBar() {
        topScrimBar.alpha = 0.0
        topScrimBar.isHidden = true
        view.addSubview(topScrimBar)

        // 滑动手势返回控制台
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handleScrimPan(_:)))
        topScrimBar.addGestureRecognizer(panGesture)

        // 顶栏点击光泽扫光
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
        topScrimBar.addGestureRecognizer(tap)
    }

    private func setupBottomScrimBar() {
        bottomScrimBar.alpha = 0.0
        bottomScrimBar.isHidden = true
        bottomScrimBar.backgroundColor = UIColor(red: 19/255.0, green: 21/255.0, blue: 27/255.0, alpha: 1.0)
        view.addSubview(bottomScrimBar)
    }

    public func updateTavernWebViewLayout() {
        let bottomInset = currentKeyboardHeight
        let height = max(0, view.bounds.height - fixedStatusBarHeight - bottomInset)
        tavernWebView?.frame = CGRect(
            x: 0,
            y: fixedStatusBarHeight,
            width: view.bounds.width,
            height: height
        )

        // 底部通底设计：底边直通屏幕物理底端，废弃独立底边色块，防止接缝与浮空割裂
        bottomScrimBar.frame = .zero
        bottomScrimBar.alpha = 0.0
        bottomScrimBar.isHidden = true
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        // 1. 测定并持久化硬件状态栏/安全区高度 (Android statusBarFixedPx 对齐)
        let rawSafeTop = view.safeAreaInsets.top
        if rawSafeTop > 0 {
            fixedStatusBarHeight = max(fixedStatusBarHeight, rawSafeTop)
        }
        if fixedStatusBarHeight <= 0 {
            let screenH = max(view.bounds.height, view.bounds.width)
            fixedStatusBarHeight = screenH >= 852.0 ? 54.0 : (screenH >= 812.0 ? 47.0 : 20.0)
        }

        // 测定并持久化底部物理安全区高度 (全面屏 iPhone 通常为 34pt，旧款非全面屏为 0pt)
        let rawSafeBottom = view.safeAreaInsets.bottom
        if rawSafeBottom > 0 {
            fixedBottomSafeInset = max(fixedBottomSafeInset, rawSafeBottom)
        }
        if fixedBottomSafeInset <= 0 {
            let screenH = max(view.bounds.height, view.bounds.width)
            fixedBottomSafeInset = screenH >= 812.0 ? 34.0 : 0.0
        }

        // 2. 原生变色龙顶条带排布于屏幕顶端 [0, 0, width, fixedStatusBarHeight]
        topScrimBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: fixedStatusBarHeight)

        // 底部通底设计：废弃底边硬切原生色块，保持 zero 与隐藏
        bottomScrimBar.frame = .zero
        bottomScrimBar.isHidden = true

        // 3. 酒馆 WebView 下移 fixedStatusBarHeight，底边直通屏幕物理边缘，输入法软键盘弹出时平滑避让
        updateTavernWebViewLayout()

        // 4. 布局流光指引：通过硬件雷达计算在灵动岛左侧安全翼区居中
        if let hint = shimmerHint {
            let flanks = IslandHardwareRadar.shared.calculateFlanks(for: view, overrideSafeTop: fixedStatusBarHeight)
            hint.frame = flanks.leftFlank
        }

        view.bringSubviewToFront(topScrimBar)
        view.bringSubviewToFront(bottomScrimBar)
        if let hint = shimmerHint {
            view.bringSubviewToFront(hint)
        }
    }

    /**
     * 进入酒馆全沉浸态 (由 TarvenEnvPlugin.enterImmersive 调用)
     */
    @discardableResult
    public func enterImmersive(url: URL, showGestureHint: Bool = true, localSession: Bool = false,
                               username: String? = nil, password: String? = nil) -> Bool {
        guard let validated = try? IOSNavigationPolicy.validatedURL(url.absoluteString),
              let wv = tavernWebView else { return false }
        let url = validated
        cancelStartupRetry()
        updateRemoteCredentials(url: url, username: username, password: password)
        let isAlreadyOnUrl = currentTavernUrl == url && wv.url.map { IOSNavigationPolicy.sameOrigin($0, url) } == true
        let isAlreadyLoadingSameUrl = (currentTavernUrl == url && wv.isLoading)
        currentTavernUrl = url
        isTavernActive = true
        hasSampledOnce = false

        if isAlreadyOnUrl {
            // 已在目标页面，检查 DOM ready 状态，若已就绪直接产生信号并执行取色
            wv.evaluateJavaScript("document.readyState") { [weak self] result, _ in
                guard let self = self else { return }
                if let state = result as? String, (state == "interactive" || state == "complete") {
                    let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
                    let loadedFile = docsUrl.appendingPathComponent("tavern-rendered.txt")
                    try? "loaded".write(to: loadedFile, atomically: true, encoding: .utf8)
                    self.chameleonEngine?.sample { color, isDark in
                        self.topScrimBar.setColor(color, animated: false)
                        self.shimmerHint?.updateTone(isDarkScrim: isDark)
                    }
                }
            }
        } else if !isAlreadyLoadingSameUrl {
            let navigation = wv.load(URLRequest(url: url))
            startupNavigation = localSession ? navigation : nil
        }

        wv.isHidden = false
        topScrimBar.isHidden = false
        bottomScrimBar.isHidden = true

        view.setNeedsLayout()
        view.layoutIfNeeded()

        // 优雅隐藏系统状态栏与小白条并淡入酒馆
        UIView.animate(withDuration: 0.25, animations: {
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
            wv.alpha = 1.0
            self.topScrimBar.alpha = 1.0
            self.bottomScrimBar.alpha = 0.0
            self.consoleWebView?.alpha = 0.0
        }) { _ in
            guard self.isTavernActive, self.currentTavernUrl == url else { return }
            self.consoleWebView?.isHidden = true
            self.startChameleon()

            // 首次进入挂载流光文字指引
            if showGestureHint && !ShimmerHintView.isUsed {
                self.showGestureHint()
            }
        }
        return true
    }

    /**
     * 退出沉浸态返回控制台
     */
    public func exitImmersive() {
        cancelStartupRetry()
        guard isTavernActive else { return }
        isTavernActive = false

        consoleWebView?.isHidden = false
        chameleonEngine?.stopPolling()
        shimmerHint?.dismiss(animated: false)

        UIView.animate(withDuration: 0.25, animations: {
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
            self.consoleWebView?.alpha = 1.0
            self.tavernWebView?.alpha = 0.0
            self.topScrimBar.alpha = 0.0
            self.bottomScrimBar.alpha = 0.0
        }) { _ in
            guard !self.isTavernActive else { return }
            self.tavernWebView?.isHidden = true
            self.topScrimBar.isHidden = true
            self.bottomScrimBar.isHidden = true
        }
    }

    public func reloadTavern(ignoreCache: Bool = false) -> Bool {
        guard let url = currentTavernUrl, let webView = tavernWebView else { return false }
        cancelStartupRetry()
        let generation = navigationGeneration
        let reload = { [weak self, weak webView] in
            guard let self, let webView, self.navigationGeneration == generation,
                  self.currentTavernUrl == url, self.tavernWebView === webView else { return }
            if webView.url.map({ IOSNavigationPolicy.sameOrigin($0, url) }) != true {
                // An initial provisional failure can leave WebKit without a committed page.
                webView.load(URLRequest(url: url))
            } else if ignoreCache {
                webView.reloadFromOrigin()
            } else {
                webView.reload()
            }
        }
        if ignoreCache {
            // 仅清理 HTTP 磁盘与内存缓存，绝不触碰 LocalStorage / IndexedDB / Cookies（保护酒馆插件记录与登录态）
            let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
            WKWebsiteDataStore.default().removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) {
                DispatchQueue.main.async(execute: reload)
            }
        } else {
            reload()
        }
        return true
    }

    public func setPullToRefresh(_ enabled: Bool) -> Bool {
        pullToRefreshEnabled = enabled
        guard let scrollView = tavernWebView?.scrollView else { return true }
        if enabled {
            if pullRefreshControl == nil {
                let control = UIRefreshControl()
                control.addTarget(self, action: #selector(refreshTavern(_:)), for: .valueChanged)
                pullRefreshControl = control
            }
            scrollView.refreshControl = pullRefreshControl
        } else {
            pullRefreshControl?.endRefreshing()
            scrollView.refreshControl = nil
            pullRefreshControl = nil
        }
        return true
    }

    @objc private func refreshTavern(_ control: UIRefreshControl) {
        if !reloadTavern() { control.endRefreshing() }
    }

    func updateRemoteCredentials(url: URL, username: String?, password: String?) {
        credentialOrigin = username == nil ? nil : url
        credentials = username.map { URLCredential(user: $0, password: password ?? "", persistence: .forSession) }
    }

    func clearRemoteCredentials() {
        credentials = nil
        credentialOrigin = nil
    }

    public func clearTavernSession() {
        exitImmersive()
        clearRemoteCredentials()
        currentTavernUrl = nil
        tavernWebView?.stopLoading()
        tavernWebView?.loadHTMLString("", baseURL: nil)
    }

    private func showGestureHint() {
        shimmerHint?.removeFromSuperview()

        let flanks = IslandHardwareRadar.shared.calculateFlanks(for: view, overrideSafeTop: fixedStatusBarHeight)
        let hint = ShimmerHintView(frame: flanks.leftFlank)
        hint.alpha = 0.0
        view.addSubview(hint)
        view.bringSubviewToFront(hint)
        self.shimmerHint = hint

        UIView.animate(withDuration: 0.3) {
            hint.alpha = 0.85
        }
    }

    private func startChameleon() {
        let current = renderSettings
        guard current.immersiveColor else {
            let fallback = UIColor(red: 30.0/255.0, green: 30.0/255.0, blue: 30.0/255.0, alpha: 1.0)
            topScrimBar.setColor(fallback, animated: false)
            bottomScrimBar.backgroundColor = fallback
            view.backgroundColor = fallback
            return
        }

        if current.colorExtractionMode == "once" {
            chameleonEngine?.stopPolling()
            sampleChameleonNow { [weak self] _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self = self, self.isTavernActive, self.renderSettings.colorExtractionMode == "once" else { return }
                    self.sampleChameleonNow { [weak self] _, _ in
                        self?.hasSampledOnce = true
                        self?.chameleonEngine?.stopPolling()
                    }
                }
            }
        } else {
            hasSampledOnce = false
            chameleonEngine?.startPolling { [weak self] color, isDark in
                guard let self = self else { return }
                self.topScrimBar.setColor(color)
                self.bottomScrimBar.backgroundColor = color
                self.view.backgroundColor = color
                self.shimmerHint?.updateTone(isDarkScrim: isDark)
            }
        }
    }

    /**
     * 立即执行变色龙全精度采样并驱动顶栏变色
     */
    public func sampleChameleonNow(completion: ((UIColor, Bool) -> Void)? = nil) {
        guard renderSettings.immersiveColor else {
            let fallback = UIColor(red: 30.0/255.0, green: 30.0/255.0, blue: 30.0/255.0, alpha: 1.0)
            completion?(fallback, true)
            return
        }
        self.chameleonEngine?.sample { [weak self] color, isDark in
            guard let self = self else { return }
            self.topScrimBar.setColor(color, animated: true)
            UIView.animate(withDuration: 0.25) {
                self.bottomScrimBar.backgroundColor = color
                self.view.backgroundColor = color
            }
            self.shimmerHint?.updateTone(isDarkScrim: isDark)
            completion?(color, isDark)
        }
    }

    /**
     * 动态切换酒馆主题 (支持官方 Preset Themes: Celestial Macaron, Cappuccino, Azure, Dark Lite 等)
     */
    public func applyThemeToTavern(themeName: String) {
        guard let wv = tavernWebView else { return }
        let escapedName = themeName.replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (async function() {
            var name = '\(escapedName)';
            var select = document.getElementById('themes');
            if (select) {
                select.value = name;
                if (window.$) {
                    $(select).trigger('change');
                } else {
                    select.dispatchEvent(new Event('change', { bubbles: true }));
                }
            }
            if (typeof applyTheme === 'function') {
                applyTheme(name);
            }
            if (!window.themes || !window.themes.length) {
                try {
                    var res = await fetch('/api/themes/get');
                    if (res.ok) window.themes = await res.json();
                } catch(e) {}
            }
            var targetTheme = (window.themes || []).find(function(t) { return t.name === name; });
            if (targetTheme && targetTheme.blur_tint_color) {
                document.documentElement.style.setProperty('--SmartThemeBlurTintColor', targetTheme.blur_tint_color);
                var meta = document.querySelector('meta[name=theme-color]');
                if (meta) meta.setAttribute('content', targetTheme.blur_tint_color);
                var tb = document.getElementById('top-bar');
                if (tb) tb.style.backgroundColor = targetTheme.blur_tint_color;
            } else {
                var presets = {
                    'SC Bordeaux': 'rgba(36, 14, 24, 0.55)',
                    'Celestial Macaron': 'rgba(23, 36, 55, 0.9)',
                    'Cappuccino': 'rgba(34, 30, 32, 0.95)',
                    'Azure': 'rgba(28, 41, 56, 0.61)',
                    'Dark Lite': 'rgba(19, 21, 27, 0.95)'
                };
                if (presets[name]) {
                    var c = presets[name];
                    document.documentElement.style.setProperty('--SmartThemeBlurTintColor', c);
                    var m = document.querySelector('meta[name=theme-color]');
                    if (m) m.setAttribute('content', c);
                    var b = document.getElementById('top-bar');
                    if (b) b.style.backgroundColor = c;
                    if (name === 'SC Bordeaux') {
                        var bg1 = document.getElementById('bg1');
                        if (bg1) {
                            bg1.style.backgroundImage = 'url("/backgrounds/sillyclient-bg-8k.jpg")';
                            bg1.style.backgroundSize = 'cover';
                            bg1.style.opacity = '1';
                        }
                    }
                }
            }
            return document.documentElement.style.getPropertyValue('--SmartThemeBlurTintColor') || name;
        })();
        """
        wv.evaluateJavaScript(js) { [weak self] res, err in
            if let err = err {
                NSLog("[TavernViewController] applyThemeToTavern failed: %@", err.localizedDescription)
            } else {
                NSLog("[TavernViewController] applyThemeToTavern succeeded for '%@': %@", themeName, String(describing: res))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.sampleChameleonNow()
            }
        }
    }

    /**
     * 动态应用自定义主色调 (custom_tint)
     */
    public func applyCustomTintToTavern(tintColor: String) {
        guard let wv = tavernWebView else { return }
        let escapedColor = tintColor.replacingOccurrences(of: "'", with: "\\'")
        let js = """
        (function() {
            var color = '\(escapedColor)';
            document.documentElement.style.setProperty('--SmartThemeBlurTintColor', color);
            var meta = document.querySelector('meta[name=theme-color]');
            if (meta) meta.setAttribute('content', color);
            var tb = document.getElementById('top-bar');
            if (tb) tb.style.backgroundColor = color;
            return color;
        })();
        """
        wv.evaluateJavaScript(js) { [weak self] res, err in
            if let err = err {
                NSLog("[TavernViewController] applyCustomTintToTavern failed: %@", err.localizedDescription)
            } else {
                NSLog("[TavernViewController] applyCustomTintToTavern succeeded: %@", String(describing: res))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.sampleChameleonNow()
            }
        }
    }

    @objc private func handleTavernTap() {
        let settings = renderSettings
        if settings.immersiveColor && settings.clickEffect {
            topScrimBar.sweepGloss()
        }
        if settings.immersiveColor && (settings.colorExtractionMode == "realtime" || !hasSampledOnce) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self, self.renderSettings.immersiveColor else { return }
                if self.renderSettings.colorExtractionMode == "realtime" || !self.hasSampledOnce {
                    self.sampleChameleonNow()
                }
            }
        }
    }

    @objc private func handleScrimTap() {
        let settings = renderSettings
        if settings.immersiveColor && settings.clickEffect {
            topScrimBar.sweepGloss()
        }
    }

    @objc private func handleScrimPan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: topScrimBar)
        if gesture.state == .ended || gesture.state == .cancelled {
            if abs(translation.x) > 60.0 {
                // 左右滑动触发返回
                ShimmerHintView.markUsed()
                shimmerHint?.dismiss()
                exitImmersive()
            }
        }
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    // MARK: - Keyboard Avoidance & Memory Warnings
    @objc private func handleKeyboardNotification(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let duration = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval,
              let curveValue = userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt else { return }

        let keyboardFrameInView = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.height - keyboardFrameInView.origin.y)
        self.currentKeyboardHeight = overlap

        let animCurve = UIView.AnimationOptions(rawValue: curveValue << 16)
        UIView.animate(withDuration: duration, delay: 0, options: [animCurve, .beginFromCurrentState], animations: {
            self.updateTavernWebViewLayout()
        }, completion: nil)
    }

    @objc private func handleMemoryWarningNotification(_ notification: Notification) {
        NSLog("[TavernViewController] 收到系统内存警告 (didReceiveMemoryWarning)，执行主动清理...")
        WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], modifiedSince: Date.distantPast) { }
        NodeRunner.shared.triggerGarbageCollection()
    }

    public func focusInputFieldForTesting(completion: ((Bool) -> Void)? = nil) {
        let script = """
        (function() {
            var target = document.querySelector('#send_textarea') || document.querySelector('textarea') || document.querySelector('input[type="text"]');
            if (target) {
                target.scrollIntoView({ behavior: 'smooth', block: 'center' });
                target.focus();
                return true;
            }
            return false;
        })();
        """
        tavernWebView?.evaluateJavaScript(script) { [weak self] result, _ in
            let ok = (result as? Bool) ?? false
            // 兜底保障：若模拟器无头环境未由 WebKit 触发系统键盘通知，自动根据当前设备标准键盘高度执行避让渲染
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if let self = self, self.currentKeyboardHeight == 0 {
                    NSLog("[TavernViewController] 模拟器无头环境触发测试级标准键盘高度 (336pt) 视口避让动画")
                    self.currentKeyboardHeight = 336
                    UIView.animate(withDuration: 0.25) {
                        self.updateTavernWebViewLayout()
                    }
                }
            }
            completion?(ok)
        }
    }

    public func blurInputFieldForTesting(completion: ((Bool) -> Void)? = nil) {
        let script = "if (document.activeElement) { document.activeElement.blur(); }"
        tavernWebView?.evaluateJavaScript(script) { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if let self = self, self.currentKeyboardHeight > 0 {
                    self.currentKeyboardHeight = 0
                    UIView.animate(withDuration: 0.25) {
                        self.updateTavernWebViewLayout()
                    }
                }
                completion?(true)
            }
        }
    }

    public func ensureActiveConnection() {
        guard isTavernActive, currentTavernUrl != nil, startupNavigation == nil else { return }
        let generation = navigationGeneration
        tavernWebView?.evaluateJavaScript("document.readyState") { [weak self] res, err in
            guard let self, self.isTavernActive, self.navigationGeneration == generation else { return }
            if err != nil || (res as? String) != "complete" {
                _ = self.reloadTavern()
            }
        }
    }

    // MARK: - WKNavigationDelegate
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView == tavernWebView,
              navigationAction.targetFrame?.isMainFrame == true || navigationAction.targetFrame == nil else {
            decisionHandler(.allow)
            return
        }
        if #available(iOS 14.5, *), navigationAction.shouldPerformDownload {
            decisionHandler(.allow)
            return
        }
        guard let destination = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if destination.absoluteString == "about:blank", currentTavernUrl == nil {
            decisionHandler(.allow)
        } else if (try? IOSNavigationPolicy.validatedURL(destination.absoluteString)) != nil,
                  let current = currentTavernUrl, IOSNavigationPolicy.sameOrigin(current, destination) {
            decisionHandler(.allow)
        } else if let external = try? IOSNavigationPolicy.validatedURL(destination.absoluteString) {
            decisionHandler(.cancel)
            UIApplication.shared.open(external, options: [:])
        } else {
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let raw = navigationAction.request.url,
              let destination = try? IOSNavigationPolicy.validatedURL(raw.absoluteString) else { return nil }
        if let current = currentTavernUrl, IOSNavigationPolicy.sameOrigin(current, destination) {
            webView.load(navigationAction.request)
        } else if let external = try? IOSNavigationPolicy.validatedURL(destination.absoluteString) {
            UIApplication.shared.open(external, options: [:])
        }
        return nil
    }

    public func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
           challenge.previousFailureCount == 0, let origin = credentialOrigin, let credentials = credentials,
           let requestOrigin = IOSNavigationPolicy.originURL(scheme: space.protocol ?? "https", host: space.host, port: space.port),
           IOSNavigationPolicy.sameOrigin(origin, requestOrigin) {
            completionHandler(.useCredential, credentials)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private func cancelStartupRetry() {
        navigationGeneration += 1
        startupRetry?.cancel()
        startupRetry = nil
        startupNavigation = nil
        startupAttempts = 0
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === tavernWebView else { return }
        pullRefreshControl?.endRefreshing()
        let failure = error as NSError
        NSLog("[TavernViewController] provisional navigation failed: %@ %ld", failure.domain, failure.code)
        guard let navigation, startupNavigation === navigation, startupRetry == nil else { return }
        guard isTavernActive, let url = currentTavernUrl,
              let delay = IOSNavigationPolicy.startupRetryDelay(for: failure, attempt: startupAttempts) else {
            cancelStartupRetry()
            return
        }
        startupAttempts += 1
        let retry = DispatchWorkItem { [weak self, weak webView] in
            guard let self, let webView, self.startupNavigation === navigation else { return }
            self.startupRetry = nil
            guard self.isTavernActive, self.currentTavernUrl == url,
                  self.tavernWebView === webView, !webView.isLoading else {
                self.cancelStartupRetry()
                return
            }
            self.startupNavigation = webView.load(URLRequest(url: url))
        }
        startupRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === tavernWebView else { return }
        if let navigation, startupNavigation === navigation { cancelStartupRetry() }
        pullRefreshControl?.endRefreshing()
        let failure = error as NSError
        NSLog("[TavernViewController] navigation failed: %@ %ld", failure.domain, failure.code)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView == self.tavernWebView {
            if let navigation, startupNavigation === navigation || startupRetry != nil { cancelStartupRetry() }
            pullRefreshControl?.endRefreshing()
            let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let loadedFile = docsUrl.appendingPathComponent("tavern-rendered.txt")
            try? "loaded".write(to: loadedFile, atomically: true, encoding: .utf8)

            // 动态兜底注入底部安全区样式，确保换页或异步加载后 #send_form 依旧具备 12pt 内边距
            let injectBottomPadJs = """
            (function() {
                if (!document.getElementById('sillyclient-ios-bottom-safe-area')) {
                    var style = document.createElement('style');
                    style.id = 'sillyclient-ios-bottom-safe-area';
                    style.textContent = '#send_form { padding-bottom: max(12px, env(safe-area-inset-bottom, 12px)) !important; box-sizing: border-box !important; }';
                    (document.head || document.documentElement).appendChild(style);
                }
            })();
            """
            webView.evaluateJavaScript(injectBottomPadJs, completionHandler: nil)

            // 页面 DOM 加载完毕，立即执行变色龙零色差取色
            self.chameleonEngine?.sample { [weak self] color, isDark in
                guard let self = self else { return }
                self.topScrimBar.setColor(color, animated: false)
                self.shimmerHint?.updateTone(isDarkScrim: isDark)
            }
        }
    }

    // MARK: - WKUIDelegate (JavaScript 弹窗原生代理，杜绝静默失败与冲突)
    private var activeAlertCompletion: (() -> Void)?

    public func dismissActiveAlert() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.activeAlertCompletion?()
            self.activeAlertCompletion = nil
            let presenter = self.presentedViewController ?? self
            if let alert = presenter as? UIAlertController ?? presenter.presentedViewController as? UIAlertController {
                alert.dismiss(animated: true, completion: nil)
            }
        }
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        NSLog("[TavernViewController] Intercepted JavaScript Alert: %@", message)
        var hasCalled = false
        let safeCompletion: () -> Void = {
            if !hasCalled {
                hasCalled = true
                completionHandler()
            }
        }
        let alert = UIAlertController(title: "酒馆提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default, handler: { [weak self] _ in
            self?.activeAlertCompletion = nil
            safeCompletion()
        }))
        self.activeAlertCompletion = safeCompletion
        let presenter = self.presentedViewController ?? self
        presenter.present(alert, animated: true)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        NSLog("[TavernViewController] Intercepted JavaScript Confirm: %@", message)
        var hasCalled = false
        let safeCompletion: (Bool) -> Void = { res in
            if !hasCalled {
                hasCalled = true
                completionHandler(res)
            }
        }
        let alert = UIAlertController(title: "请确认", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: { [weak self] _ in
            self?.activeAlertCompletion = nil
            safeCompletion(false)
        }))
        alert.addAction(UIAlertAction(title: "确定", style: .default, handler: { [weak self] _ in
            self?.activeAlertCompletion = nil
            safeCompletion(true)
        }))
        self.activeAlertCompletion = { safeCompletion(false) }
        let presenter = self.presentedViewController ?? self
        presenter.present(alert, animated: true)
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        NSLog("[TavernViewController] Intercepted JavaScript Prompt: %@", prompt)
        var hasCalled = false
        let safeCompletion: (String?) -> Void = { res in
            if !hasCalled {
                hasCalled = true
                completionHandler(res)
            }
        }
        let alert = UIAlertController(title: prompt, message: nil, preferredStyle: .alert)
        alert.addTextField { tf in tf.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: { [weak self] _ in
            self?.activeAlertCompletion = nil
            safeCompletion(nil)
        }))
        alert.addAction(UIAlertAction(title: "确定", style: .default, handler: { [weak self, weak alert] _ in
            self?.activeAlertCompletion = nil
            safeCompletion(alert?.textFields?.first?.text)
        }))
        self.activeAlertCompletion = { safeCompletion(nil) }
        let presenter = self.presentedViewController ?? self
        presenter.present(alert, animated: true)
    }

    // MARK: - WKUIDelegate Media Capture Permission (iOS 15+)
    @available(iOS 15.0, *)
    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        NSLog("[TavernViewController] requestMediaCapturePermissionFor type: \(type.rawValue), origin: \(origin.host)")
        guard let current = currentTavernUrl,
              let requested = IOSNavigationPolicy.originURL(scheme: origin.protocol, host: origin.host, port: origin.port),
              IOSNavigationPolicy.sameOrigin(current, requested) else {
            decisionHandler(.deny)
            return
        }
        decisionHandler(.prompt)
    }

    // MARK: - UIDocumentPickerDelegate & Testing
    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        NSLog("[TavernViewController] DocumentPicker didPickDocumentsAt: %@", urls)
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        NSLog("[TavernViewController] DocumentPicker was cancelled")
    }

    public func presentDocumentPickerForTesting() {
        var contentTypes: [UTType] = [.image, .png, .json]
        if let customZip = UTType(filenameExtension: "zip") {
            contentTypes.append(customZip)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.modalPresentationStyle = .formSheet
        let presenter = self.presentedViewController ?? self
        presenter.present(picker, animated: true) {
            let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let marker = docsUrl.appendingPathComponent("native-picker-presented.txt")
            try? "tavern_picker".write(to: marker, atomically: true, encoding: .utf8)
        }
    }

    public func presentExportSheetForTesting() {
        let tempDir = FileManager.default.temporaryDirectory
        let exportUrl = tempDir.appendingPathComponent("SillyTavern-Export-Chat.json")
        let jsonSample = """
        {
          "character": "Seraphina",
          "exportDate": "2026-09-24",
          "model": "deepseek-chat",
          "mes": [
            { "user": "User", "text": "你好！" },
            { "character": "Seraphina", "text": "你好，旅行者！欢迎来到酒馆。" }
          ]
        }
        """
        try? jsonSample.write(to: exportUrl, atomically: true, encoding: .utf8)
        let activityVC = UIActivityViewController(activityItems: [exportUrl], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = self.view
            popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
        }
        let presenter = self.presentedViewController ?? self
        presenter.present(activityVC, animated: true) {
            let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let marker = docsUrl.appendingPathComponent("native-export-presented.txt")
            try? "export_sheet_presented".write(to: marker, atomically: true, encoding: .utf8)
        }
    }

    public func dismissActiveExportSheet() {
        let presenter = self.presentedViewController ?? self
        if let act = presenter as? UIActivityViewController ?? presenter.presentedViewController as? UIActivityViewController {
            act.dismiss(animated: true, completion: nil)
        }
    }
}
