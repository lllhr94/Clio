import Prose
import SwiftUI
import UIKit
import WebKit

/// In-memory open-ended inline visual source rendered inside Clio's offline sandbox (`SVG`, `HTML`, or `Mermaid`).
struct InlineVisualSource: Equatable, Hashable, Sendable {
    let kind: InlineCanvasKind
    let source: String

    var contentHash: UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in kind.rawValue.utf8 { h ^= UInt64(b); h &*= 1099511628211 }
        h ^= 0x7C; h &*= 1099511628211
        for b in source.utf8 { h ^= UInt64(b); h &*= 1099511628211 }
        return h
    }
}

/// A local HTML or SVG document, viewed in an isolated web view with no connection to Roam.
struct InteractiveDocument: Equatable, Sendable {
    let url: URL
    var root = Workspace.root
    var mount: MountedFolder? = nil

    static func supports(_ url: URL) -> Bool {
        ["html", "htm", "svg"].contains(url.pathExtension.lowercased())
    }

    var shareURL: URL? {
        let resolved = url.resolvingSymlinksInPath()
        return Workspace.isInsideRealRoot(resolved, root: root) ? resolved : nil
    }

    fileprivate var fileInfo: (url: URL, revision: String)? {
        guard Self.supports(url) else { return nil }
        if let mount {
            guard MountedFolders.isCurrent(mount),
                  let opened = MountedFolders.openForUI(mount) else { return nil }
            defer { opened.token.stop() }
            let resolved = url.resolvingSymlinksInPath()
            guard Workspace.isInsideRealRoot(resolved, root: opened.url),
                  let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, size <= PreparedPreview.limit else { return nil }
            let changed = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            return (resolved, "\(mount.id)|\(resolved.path)|\(size)|\(changed)")
        }
        guard let path = shareURL,
              let values = try? path.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= PreparedPreview.limit else { return nil }
        let changed = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        return (path, "\(path.path)|\(size)|\(changed)")
    }
}

/// Give WebKit access to one copy carrying our policy, never the original document's neighbours.
final class PreparedPreview: Sendable {
    static let limit = 12 * 1024 * 1024
    let file: URL

    private init(file: URL) { self.file = file }

    deinit { try? FileManager.default.removeItem(at: file) }

    static func make(_ document: InteractiveDocument, theme: CardStyleKit.Theme? = nil) -> PreparedPreview? {
        let mountScope = document.mount.flatMap { MountedFolders.openForUI($0) }
        defer { mountScope?.token.stop() }
        if document.mount != nil, mountScope == nil { return nil }
        let effectiveRoot = mountScope?.url ?? document.root
        let resolved = document.url.resolvingSymlinksInPath()
        guard Self.supports(document.url), Workspace.isInsideRealRoot(resolved, root: effectiveRoot),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= limit,
              let reader = try? FileHandle(forReadingFrom: resolved) else { return nil }
        defer { try? reader.close() }
        guard let data = try? reader.read(upToCount: limit + 1), data.count <= limit,
              let source = String(data: data, encoding: .utf8) else { return nil }

        let isSVG = document.url.pathExtension.lowercased() == "svg"
        let child = (isSVG ? "<!doctype html><html><body>" : "") + source
        // Put the child policy after its doctype when present, to keep standards-mode sizing.
        let policy = """
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="\(restricted); frame-src 'none'">
        """
        let assets: String
        if let theme, !isSVG, CardStyleKit.isOptedIn(source) {
            assets = CardStyleKit.injection(theme: theme)
        } else {
            assets = ""
        }
        let payload: String
        if let doctype = child.range(of: #"^\s*<!doctype\s+[^>]+>"#, options: [.regularExpression, .caseInsensitive]) {
            payload = String(child[..<doctype.upperBound]) + policy + assets + String(child[doctype.upperBound...])
        } else {
            payload = policy + assets + child
        }
        let quoted = payload.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="\(restricted); frame-src 'self' about:">
        <style>html,body{margin:0;width:100%;height:100%}iframe{display:block;border:0;width:100%;height:100%}</style>
        </head><body><iframe sandbox="allow-scripts" title="Preview" srcdoc="\(quoted)"></iframe></body></html>
        """
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("clio-preview-\(UUID().uuidString).html")
        let preview = PreparedPreview(file: file)
        guard (try? Data(html.utf8).write(to: file, options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return preview
    }

    /// Builds an offline CSP-sandboxed preview from an in-memory inline `SVG`, `HTML`, or `Mermaid` block,
    /// automatically injecting Clio's `CardStyleKit` paper-ink theme tokens so generated graphics feel native.
    static func makeInline(
        _ inline: InlineVisualSource, theme: CardStyleKit.Theme, fitsChat: Bool = false
    ) -> PreparedPreview? {
        guard !inline.source.isEmpty, inline.source.utf8.count <= 2 * 1024 * 1024 else { return nil }
        let policy = """
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="\(restricted); frame-src 'none'">
        """
        let styleKit = CardStyleKit.injection(theme: theme)
        let heightReporter = """
        <script>
        (() => {
          const report = (ready) => {
            try {
              const svg = document.querySelector('svg');
              const bodyRect = document.body ? document.body.getBoundingClientRect().height : 0;
              const rectH = svg ? Math.ceil(svg.getBoundingClientRect().height + 28) : 0;
              const h = Math.ceil(rectH > 20 ? Math.max(rectH, bodyRect) : bodyRect);
              if (h > 20) window.parent.postMessage({ __clioHeight: h, __clioReady: !!ready }, '*');
            } catch (_) {}
          };
          window.addEventListener('load', () => { report(true); setTimeout(() => report(true), 80); });
          if (typeof ResizeObserver !== 'undefined') {
            new ResizeObserver(() => report(true)).observe(document.body || document.documentElement);
          }
          setTimeout(() => report(true), 60);
        })();
        </script>
        """
        let child: String
        switch inline.kind {
        case .svg:
            child = """
            <!doctype html><html><head>\(policy)\(styleKit)
            <style>html,body{height:auto;min-height:0}body{padding:14px;display:flex;justify-content:center;align-items:flex-start}svg{width:100%;max-width:100%;height:auto;display:block}</style>
            </head><body>\(inline.source)\(heightReporter)</body></html>
            """
        case .html:
            let hasDoc = inline.source.range(of: #"^\s*<!doctype\s+[^>]+>"#, options: [.regularExpression, .caseInsensitive]) != nil
            let inner = hasDoc ? inline.source : "<!doctype html><html><head></head><body style=\"padding:14px\">\(inline.source)</body></html>"
            let injected: String
            if let doctype = inner.range(of: #"^\s*<!doctype\s+[^>]+>"#, options: [.regularExpression, .caseInsensitive]) {
                injected = String(inner[..<doctype.upperBound]) + policy + styleKit + String(inner[doctype.upperBound...])
            } else {
                injected = policy + styleKit + inner
            }
            let overflow = fitsChat ? ";overflow:hidden" : ""
            let htmlSizing = "<style>html,body{height:auto;min-height:0\(overflow)}</style>"
            if let closeBody = injected.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
                child = String(injected[..<closeBody.lowerBound]) + htmlSizing + heightReporter + String(injected[closeBody.lowerBound...])
            } else {
                child = injected + htmlSizing + heightReporter
            }
        case .mermaid:
            let mermaidJS = Self.bundledMermaidJS() ?? ""
            let encoded = inline.source
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let dark = theme.scheme == "dark"
            let bg = dark ? (theme.oled ? "#000000" : "#201e1b") : (theme.white ? "#ffffff" : "#f6f2e9")
            let raised = dark ? (theme.oled ? "#141311" : "#2a2723") : "#fffdf7"
            let ink = dark ? "#f0e9db" : "#27231e"
            let rule = dark ? "#51493e" : "#cfc4b2"
            child = """
            <!doctype html><html><head>\(policy)\(styleKit)
            <style>html,body{height:auto;min-height:0}body{padding:14px;background:\(bg)}#m-root{display:flex;justify-content:center;width:100%}#m-root svg{max-width:100%;height:auto}.m-err{color:var(--stop);font:13px/1.5 ui-monospace,monospace;white-space:pre-wrap}</style>
            <script>\(mermaidJS)</script>
            </head><body><div id="m-root"><pre class="mermaid">\(encoded)</pre></div>
            <script>
            (async () => {
              const postHeight = () => {
                try {
                  const svg = document.querySelector('#m-root svg');
                  const root = document.getElementById('m-root');
                  const rootH = root ? Math.ceil(root.getBoundingClientRect().height + 28) : 0;
                  const rectH = svg ? Math.ceil(svg.getBoundingClientRect().height + 28) : 0;
                  const h = Math.max(rootH, rectH, 80);
                  window.parent.postMessage({ __clioHeight: h, __clioReady: true }, '*');
                } catch (_) {
                  window.parent.postMessage({ __clioHeight: 200, __clioReady: true }, '*');
                }
              };
              if (typeof mermaid === 'undefined') {
                document.getElementById('m-root').innerHTML = '<div class="m-err">Mermaid 引擎未加载</div>';
                postHeight();
                return;
              }
              try {
                mermaid.initialize({
                  startOnLoad: false,
                  securityLevel: 'strict',
                  theme: 'base',
                  themeVariables: {
                    background: '\(bg)',
                    primaryColor: '\(raised)',
                    primaryTextColor: '\(ink)',
                    primaryBorderColor: '\(theme.accent)',
                    lineColor: '\(rule)',
                    secondaryColor: '\(raised)',
                    tertiaryColor: '\(bg)',
                    edgeLabelBackground: '\(bg)',
                    clusterBkg: '\(raised)',
                    clusterBorder: '\(rule)',
                    nodeTextColor: '\(ink)',
                    textColor: '\(ink)',
                    fontFamily: 'system-ui, -apple-system, sans-serif',
                    fontSize: '14px'
                  }
                });
                const src = document.querySelector('.mermaid').textContent;
                const { svg } = await mermaid.render('clio-mmd', src);
                document.getElementById('m-root').innerHTML = svg;
              } catch (e) {
                document.getElementById('m-root').innerHTML = '<div class="m-err">图表语法解析失败：' + String(e && e.message || e) + '</div>';
              }
              requestAnimationFrame(() => {
                postHeight();
                setTimeout(postHeight, 60);
              });
            })();
            </script></body></html>
            """
        }

        // Varying the iframe's viewport with its measured content creates a feedback loop
        // for CSS using vh, percentage heights or height media queries. Only its host follows content.
        let frameHeight = fitsChat ? "\(inlineHeightLimit)px" : "100%"
        let overflow = fitsChat ? ";overflow:hidden" : ""
        let quoted = child.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="\(restricted); frame-src 'self' about:">
        <style>html,body{margin:0;width:100%;height:100%;background:transparent\(overflow)}iframe{display:block;border:0;width:100%;height:\(frameHeight)}</style>
        <script>
        window.__clioMeasuredHeight = 0;
        window.__clioChildReady = false;
        window.addEventListener('message', function(e) {
          if (e.source === document.getElementById('clio-frame')?.contentWindow && e.data && typeof e.data.__clioHeight === 'number' && e.data.__clioHeight > 20) {
            window.__clioMeasuredHeight = Math.ceil(e.data.__clioHeight);
            if (e.data.__clioReady) {
              window.__clioChildReady = true;
              if (!window.__clioHeightScheduled) {
                window.__clioHeightScheduled = true;
                requestAnimationFrame(() => {
                  window.__clioHeightScheduled = false;
                  const height = window.__clioMeasuredHeight;
                  if (Number.isFinite(height) && height !== window.__clioLastSentHeight) {
                    window.__clioLastSentHeight = height;
                    window.webkit?.messageHandlers?.clioInlineHeight?.postMessage(height);
                  }
                });
              }
            }
          }
        });
        </script>
        </head><body><iframe id="clio-frame" sandbox="allow-scripts" title="Preview" srcdoc="\(quoted)"></iframe></body></html>
        """
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("clio-inline-\(UUID().uuidString).html")
        let preview = PreparedPreview(file: file)
        guard (try? Data(html.utf8).write(to: file, options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return preview
    }

    static let inlineHeightLimit = 1200

    private static let cachedMermaidLock = NSLock()
    private static var cachedMermaidSource: String?

    static func hasBundledMermaidJS() -> Bool {
        bundledMermaidJS() != nil
    }

    private static func bundledMermaidJS() -> String? {
        cachedMermaidLock.lock()
        if let cached = cachedMermaidSource {
            cachedMermaidLock.unlock()
            return cached
        }
        cachedMermaidLock.unlock()
        guard let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
              let raw = try? String(contentsOf: url, encoding: .utf8),
              !raw.isEmpty else {
            return nil
        }
        // Prevent embedded `</script>` sequences inside minified JS from breaking inline script tag.
        let safe = raw.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        cachedMermaidLock.lock()
        cachedMermaidSource = safe
        cachedMermaidLock.unlock()
        return safe
    }

    private static func supports(_ url: URL) -> Bool {
        InteractiveDocument.supports(url)
    }

    // The outer and inner documents both need inline styles and scripts. The child inherits the outer policy,
    // then forbids frames as well. No local resources, workers, forms, or network connections are allowed.
    private static let restricted = """
    default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline';     img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; object-src 'none';     worker-src 'none'; form-action 'none'; base-uri 'none'
    """
}

private struct PreviewRequest: Equatable {
    let document: InteractiveDocument
    let theme: CardStyleKit.Theme
}

extension CardStyleKit.Theme {
    @MainActor
    static func visualScheme(fallback: ColorScheme) -> ColorScheme {
        switch Clio.Theme.shared.scheme {
        case "light": return .light
        case "dark": return .dark
        default: return fallback
        }
    }

    @MainActor
    static func visualTheme(scheme: ColorScheme) -> Self {
        let dark = scheme == .dark
        var theme = current(dark: dark)
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        func hex(_ color: Color) -> String? {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(color).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            let rgb = [r, g, b].map { Int((min(1, max(0, $0)) * 255).rounded()) }
            return String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2])
        }
        theme.paperOverride = hex(Ink.paper)
        theme.raisedOverride = hex(Ink.paperRaised)
        theme.inkOverride = hex(Ink.ink)
        return theme
    }

    @MainActor
    static func resolvedVisualTheme(fallbackDark: Bool) -> Self {
        let scheme = visualScheme(fallback: fallbackDark ? .dark : .light)
        return visualTheme(scheme: scheme)
    }

    @MainActor
    static func current(dark: Bool) -> Self {
        let look = Clio.Theme.shared
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let color = UIColor(Ink.accent).resolvedColor(with: traits)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        var snapshot = Self(scheme: dark ? "dark" : "light", palette: look.key, oled: look.oled, white: look.white)
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            let rgb = [red, green, blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
            snapshot.accent = String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2])
        }
        return snapshot
    }
}

@MainActor
private enum PreviewRules {
    private static var loading: Task<WKContentRuleList?, Never>?
    static var lastError: String?

    static func get() async -> WKContentRuleList? {
        if let loading { return await loading.value }
        let load = Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<WKContentRuleList?, Never>) in
                // WebKit Content Blocker regex subset does NOT support `|` alternation or `(...)` groups;
                // each allowed offline scheme must be its own `ignore-previous-rules` entry.
                WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "clio-offline-preview-v2",
                    encodedContentRuleList: #"""
                    [
                      {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
                      {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
                      {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
                      {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
                      {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
                    ]
                    """#
                ) { rules, error in
                    Task { @MainActor in
                        if let error { PreviewRules.lastError = error.localizedDescription }
                    }
                    continuation.resume(returning: rules)
                }
            }
        }
        loading = load
        let rules = await load.value
        if rules == nil { loading = nil }
        return rules
    }
}

@MainActor
private final class InlineHeightReceiver: NSObject, WKScriptMessageHandler {
    var receive: ((CGFloat) -> Void)?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let value = message.body as? NSNumber else { return }
        let height = CGFloat(value.doubleValue)
        if height.isFinite, height > 20 { receive?(height) }
    }
}

@MainActor
private final class InlineWidgetControlReceiver: NSObject, WKScriptMessageHandler {
    let state: InlineWidgetControlState

    init(_ state: InlineWidgetControlState) {
        self.state = state
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !message.frameInfo.isMainFrame, let json = message.body as? String else { return }
        state.receive(json)
    }
}

@MainActor
private final class OfflineWebPreview: NSObject, WKNavigationDelegate {
    let view: WKWebView
    private let preview: PreparedPreview
    private static let controlsWorld = WKContentWorld.world(name: "ClioWidgetControls")
    var onExternalLink: ((URL) -> Void)?

    func configureControls(_ state: InlineWidgetControlState?) {
        guard let state else { return }
        let userContent = view.configuration.userContentController
        // Page scripts do not see the native state handler in this isolated world.
        userContent.add(InlineWidgetControlReceiver(state), contentWorld: Self.controlsWorld, name: "clioWidgetControls")
        userContent.addUserScript(WKUserScript(
            source: InlineWidgetControl.script(restoring: state.values),
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: Self.controlsWorld
        ))
    }

    func configureInline(scheme: ColorScheme, onHeight: @escaping (CGFloat) -> Void) {
        let receiver = InlineHeightReceiver()
        receiver.receive = onHeight
        view.configuration.userContentController.add(receiver, name: "clioInlineHeight")
        view.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
    }
    private var waiting: CheckedContinuation<Bool, Never>?
    private var timer: Task<Void, Never>?
    private var snapshot: CheckedContinuation<UIImage?, Never>?
    private var snapshotTimer: Task<Void, Never>?

    init(_ preview: PreparedPreview, rules: WKContentRuleList, frame: CGRect = .zero, muted: Bool = false) {
        self.preview = preview
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.ignoresViewportScaleLimits = true
        if muted {
            configuration.mediaTypesRequiringUserActionForPlayback = .all
        }
        configuration.userContentController.add(rules)
        // WebRTC transports are separate from HTTP loading. Remove their entry points in every frame.
        var script = """
        for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection',
                           'RTCIceGatherer', 'RTCIceTransport', 'WebTransport']) {
            if (key in globalThis) {
                try { Object.defineProperty(globalThis, key, {value: undefined, configurable: false, writable: false}); } catch (_) {}
            }
        }
        """
        if muted {
            script += """
            \nfor (const key of ['AudioContext', 'webkitAudioContext', 'OfflineAudioContext', 'speechSynthesis']) {
                try {
                    if (key === 'speechSynthesis' && globalThis.speechSynthesis) {
                        globalThis.speechSynthesis.speak = function() {};
                        globalThis.speechSynthesis.cancel = function() {};
                    }
                    Object.defineProperty(globalThis, key, {value: undefined, configurable: false, writable: false});
                } catch (_) {}
            }
            if (typeof HTMLMediaElement !== 'undefined') {
                try { HTMLMediaElement.prototype.play = function() { return Promise.reject(); }; } catch (_) {}
            }
            """
        }
        configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        view = WKWebView(frame: frame, configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.isInspectable = false
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        if muted {
            view.scrollView.contentInsetAdjustmentBehavior = .never
        }
    }

    func detachInlineCallbacks() {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "clioInlineHeight")
        detachControlState()
        onExternalLink = nil
    }

    func detachControlState() {
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: "clioWidgetControls", contentWorld: Self.controlsWorld
        )
    }

    func load() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                waiting = continuation
                if view.loadFileURL(preview.file, allowingReadAccessTo: preview.file) == nil {
                    finish(false)
                    return
                }
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    self?.stop()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    func stop() {
        view.stopLoading()
        finish(false)
        finishSnapshot(nil)
    }

    func still(in rect: CGRect) async -> UIImage? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                snapshot = continuation
                let options = WKSnapshotConfiguration()
                options.rect = rect
                options.snapshotWidth = NSNumber(value: Double(rect.width))
                snapshotTimer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    self?.finishSnapshot(nil)
                }
                view.takeSnapshot(with: options) { [weak self] image, _ in
                    MainActor.assumeIsolated { self?.finishSnapshot(image) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishSnapshot(nil) }
        }
    }

    private func finishSnapshot(_ image: UIImage?) {
        snapshotTimer?.cancel()
        snapshotTimer = nil
        let continuation = snapshot
        snapshot = nil
        continuation?.resume(returning: image)
    }

    private func finish(_ ok: Bool) {
        timer?.cancel()
        timer = nil
        let continuation = waiting
        waiting = nil
        continuation?.resume(returning: ok)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if let onExternalLink, action.navigationType == .linkActivated,
           let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
           ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
           parts.host?.isEmpty == false, parts.user == nil, parts.password == nil {
            onExternalLink(url)
            return .cancel
        }
        guard let frame = action.targetFrame else { return .cancel }
        if !frame.isMainFrame {
            return ["about:srcdoc", "about:blank"].contains(url.absoluteString) ? .allow : .cancel
        }
        if url.isFileURL && url.resolvingSymlinksInPath().standardizedFileURL.path == preview.file.resolvingSymlinksInPath().standardizedFileURL.path { return .allow }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(false)
        finishSnapshot(nil)
    }
}

/// A serial thumbnail renderer. Once the image is taken, the browser goes away, also in long chats.
@MainActor
final class InteractiveThumbnails {
    static let shared = InteractiveThumbnails()
    private let cache = NSCache<NSString, UIImage>()
    private var tail: Task<UIImage?, Never>?
    private var lastJob: UUID?

    private init() {
        cache.countLimit = 24
        cache.totalCostLimit = 16 * 1024 * 1024
        _ = NotificationCenter.default.addObserver(forName: MountedFolders.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cache.removeAllObjects() }
        }
    }

    static func cacheKey(revision: String, theme: CardStyleKit.Theme) -> String {
        "\(CardStyleKit.kitVersion)|\(theme.signature)|\(revision)"
    }

    func image(for document: InteractiveDocument, theme: CardStyleKit.Theme? = nil) async -> UIImage? {
        if let mount = document.mount, !MountedFolders.isCurrent(mount) { return nil }
        let theme = theme ?? .resolvedVisualTheme(fallbackDark: UITraitCollection.current.userInterfaceStyle == .dark)
        let startRevision = MountedFolders.revision
        let revision = await Task.detached(priority: .utility) { document.fileInfo?.revision }.value
        guard !Task.isCancelled, let revision else { return nil }
        if let mount = document.mount, startRevision != MountedFolders.revision || !MountedFolders.isCurrent(mount) { return nil }
        let key = Self.cacheKey(revision: revision, theme: theme) as NSString
        if let image = cache.object(forKey: key) { return image }

        let previous = tail
        let id = UUID()
        let job = Task { [weak self] () -> UIImage? in
            _ = await previous?.value
            guard let self, !Task.isCancelled else { return nil }
            if let mount = document.mount, startRevision != MountedFolders.revision || !MountedFolders.isCurrent(mount) { return nil }
            if let image = self.cache.object(forKey: key) { return image }
            guard let image = await self.render(document, theme: theme) else { return nil }
            if let mount = document.mount, startRevision != MountedFolders.revision || !MountedFolders.isCurrent(mount) { return nil }
            if let pixels = image.cgImage {
                self.cache.setObject(image, forKey: key, cost: pixels.bytesPerRow * pixels.height)
            }
            return image
        }
        tail = job
        lastJob = id
        defer {
            if lastJob == id { tail = nil; lastJob = nil }
        }
        return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }

    private func render(_ document: InteractiveDocument, theme: CardStyleKit.Theme) async -> UIImage? {
        let prepared = await Task.detached(priority: .utility) { PreparedPreview.make(document, theme: theme) }.value
        guard let prepared, !Task.isCancelled, let rules = await PreviewRules.get(), !Task.isCancelled else { return nil }
        guard let window = await activeWindow() else { return nil }
        let safeY = max(window.safeAreaInsets.top + 20, 100)
        let size = CGSize(width: 440, height: 264)
        let web = OfflineWebPreview(prepared, rules: rules, frame: CGRect(origin: CGPoint(x: 0, y: safeY), size: size), muted: true)
        // WebKit needs a window for canvas and compositing. Place below safeAreaInsets.top so iOS 26+ never draws a top edge blur.
        window.insertSubview(web.view, at: 0)
        web.view.isUserInteractionEnabled = false
        web.view.accessibilityElementsHidden = true
        defer { web.stop(); web.view.removeFromSuperview() }
        guard await web.load() else { return nil }
        do { try await Task.sleep(for: .milliseconds(160)) } catch { return nil }
        return await web.still(in: CGRect(origin: .zero, size: size))
    }

    private func activeWindow() async -> UIWindow? {
        for _ in 0..<12 {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            if let win = windows.first(where: { $0.isKeyWindow }) ?? windows.first {
                return win
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        return nil
    }

    #if DEBUG
    var lastInlineDiagnostic: String = "none"
    #endif

    /// Renders an in-memory inline `SVG`/`HTML`/`Mermaid` visual serially using one offscreen WebView,
    /// measures its natural content height, snapshots it to a Retina `UIImage`, and releases the WebView immediately.
    func inlineSnapshot(
        for inline: InlineVisualSource,
        width: CGFloat,
        theme: CardStyleKit.Theme? = nil
    ) async -> (image: UIImage, height: CGFloat)? {
        let resolvedTheme = theme ?? .resolvedVisualTheme(fallbackDark: UITraitCollection.current.userInterfaceStyle == .dark)
        let safeWidth = max(240, min(520, width.rounded()))
        let key = "inline|\(CardStyleKit.kitVersion)|\(resolvedTheme.signature)|\(Int(safeWidth))|\(inline.contentHash)" as NSString
        if let hit = cache.object(forKey: key) {
            return (hit, hit.size.height)
        }

        let previous = tail
        let id = UUID()
        let job = Task { [weak self] () -> UIImage? in
            _ = await previous?.value
            guard let self, !Task.isCancelled else { return nil }
            if let hit = self.cache.object(forKey: key) { return hit }
            guard let image = await self.renderInline(inline, width: safeWidth, theme: resolvedTheme) else { return nil }
            if let pixels = image.cgImage {
                self.cache.setObject(image, forKey: key, cost: pixels.bytesPerRow * pixels.height)
            }
            return image
        }
        tail = job
        lastJob = id
        defer {
            if lastJob == id { tail = nil; lastJob = nil }
        }
        guard let image = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() }) else {
            return nil
        }
        return (image, image.size.height)
    }

    private func renderInline(_ inline: InlineVisualSource, width: CGFloat, theme: CardStyleKit.Theme) async -> UIImage? {
        let prepared = await Task.detached(priority: .utility) { PreparedPreview.makeInline(inline, theme: theme) }.value
        guard let prepared, !Task.isCancelled else {
            #if DEBUG
            lastInlineDiagnostic = "prepared=nil"
            #endif
            return nil
        }
        guard let rules = await PreviewRules.get(), !Task.isCancelled else {
            #if DEBUG
            lastInlineDiagnostic = "rules=nil(\(PreviewRules.lastError ?? "unknown"))"
            #endif
            return nil
        }
        guard let window = await activeWindow() else {
            #if DEBUG
            lastInlineDiagnostic = "window=nil"
            #endif
            return nil
        }
        // Position strictly below status bar / Dynamic Island safe area so iOS 26+ top scroll-edge blur never affects the snapshot.
        let safeY = max(window.safeAreaInsets.top + 20, 100)
        let web = OfflineWebPreview(prepared, rules: rules, frame: CGRect(x: 0, y: safeY, width: width, height: 120), muted: true)
        window.insertSubview(web.view, at: 0)
        web.view.isUserInteractionEnabled = false
        web.view.accessibilityElementsHidden = true
        defer { web.stop(); web.view.removeFromSuperview() }
        guard await web.load() else {
            #if DEBUG
            lastInlineDiagnostic = "load=false"
            #endif
            return nil
        }

        // Poll for postMessage height & ready signal from the sandboxed iframe (strict opaque origin safe).
        let maxPolls = inline.kind == .mermaid ? 45 : 16
        var measuredHeight: CGFloat = 260
        for _ in 0..<maxPolls {
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return nil }
            if let result = try? await web.view.evaluateJavaScript(
                "({ ready: !!window.__clioChildReady, h: Number(window.__clioMeasuredHeight || 0) })"
            ) as? [String: Any],
               let ready = result["ready"] as? Bool,
               let h = result["h"] as? NSNumber,
               h.doubleValue > 20 {
                measuredHeight = min(640, max(88, CGFloat(h.doubleValue).rounded(.up)))
                if ready { break }
            }
        }

        let finalSize = CGSize(width: width, height: measuredHeight)
        web.view.frame = CGRect(origin: CGPoint(x: 0, y: safeY), size: finalSize)
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return nil }
        let snap = await web.still(in: CGRect(origin: .zero, size: finalSize))
        #if DEBUG
        lastInlineDiagnostic = snap == nil ? "still=nil" : "ok(\(Int(width))x\(Int(measuredHeight)))"
        #endif
        return snap
    }
}

struct InteractivePreviewPage: View {
    let document: InteractiveDocument
    @Environment(\.dismiss) private var dismiss
    @State private var scope: MountedFolders.ScopeToken?

    private var shareTarget: URL? {
        if document.mount != nil, scope == nil { return nil }
        return document.shareURL
    }

    var body: some View {
        NavigationStack {
            InteractivePreviewContent(document: document)
                .background(Ink.paper.ignoresSafeArea())
                .navigationTitle(document.url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if let url = shareTarget {
                            ShareLink(item: url) { Label(L.t("actions.share"), systemImage: "square.and.arrow.up") }
                        }
                        Button(L.t("actions.done")) { dismiss() }
                    }
                }
        }
        .onAppear {
            if let mount = document.mount {
                scope = MountedFolders.openForUI(mount)?.token
            }
        }
        .onDisappear {
            scope?.stop()
            scope = nil
        }
    }
}

struct InteractivePreviewThumbnail: View {
    let document: InteractiveDocument
    @State private var image: UIImage?
    @Environment(\.colorScheme) private var scheme

    private var mountValid: Bool {
        document.mount.map(MountedFolders.isCurrent) ?? true
    }

    var body: some View {
        let resolved = CardStyleKit.Theme.visualScheme(fallback: scheme)
        let theme = CardStyleKit.Theme.visualTheme(scheme: resolved)
        Ink.paperRaised
            .aspectRatio(5.0 / 3.0, contentMode: .fit)
            .overlay {
                if mountValid, let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: Ink.Size.title))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
            .clipShape(.rect(cornerRadius: Ink.Radius.small, style: .continuous))
            .accessibilityHidden(true)
            .task(id: PreviewRequest(document: document, theme: theme)) {
                image = nil
                guard mountValid else { image = nil; return }
                let preview = await InteractiveThumbnails.shared.image(for: document, theme: theme)
                if !Task.isCancelled { image = mountValid ? preview : nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: MountedFolders.changed)) { _ in
                if !mountValid { image = nil }
            }
    }
}

struct InteractivePreviewContent: View {
    let document: InteractiveDocument
    @Environment(\.colorScheme) private var scheme
    @State private var web: OfflineWebPreview?
    @State private var ready = false
    @State private var failed = false

    var body: some View {
        let resolved = CardStyleKit.Theme.visualScheme(fallback: scheme)
        let theme = CardStyleKit.Theme.visualTheme(scheme: resolved)
        ZStack {
            if let web {
                PreviewWebView(view: web.view).opacity(ready ? 1 : 0)
                    .ignoresSafeArea(edges: .bottom)
            }
            if failed {
                Text(L.t("interactivePreview.unavailable"))
                    .font(Ink.secondary)
                    .foregroundStyle(Ink.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(Ink.Space.page)
            } else if !ready {
                ProgressView(L.t("loading.generic"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { InteractivePreviewRotation() }
        .task(id: PreviewRequest(document: document, theme: theme)) {
            web?.stop()
            web = nil
            ready = false
            failed = false
            let prepared = await Task.detached(priority: .userInitiated) { PreparedPreview.make(document, theme: theme) }.value
            let rules = await PreviewRules.get()
            guard !Task.isCancelled else { return }
            guard let prepared, let rules else { failed = true; return }
            web?.stop()
            let page = OfflineWebPreview(prepared, rules: rules)
            web = page
            let loaded = await page.load()
            guard !Task.isCancelled else { page.stop(); return }
            ready = loaded
            failed = !loaded
        }
        .onDisappear {
            web?.stop()
            web = nil
        }
    }
}

/// Keep the rest of Clio portrait. Register only the scene containing a visible preview.
@MainActor
struct InteractivePreviewRotation: UIViewRepresentable {
    private static var scenes: [ObjectIdentifier: Set<UUID>] = [:]

    static func supported(for window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let scene = window?.windowScene, scenes[ObjectIdentifier(scene)]?.isEmpty == false else { return .portrait }
        return .allButUpsideDown
    }

    func makeUIView(context: Context) -> Hook { Hook() }
    func updateUIView(_ view: Hook, context: Context) {}

    final class Hook: UIView {
        private let token = UUID()
        private weak var registered: UIWindowScene?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let next = window?.windowScene
            guard next !== registered else { return }
            if let old = registered { Self.change(old, token: token, on: false) }
            registered = next
            if let next { Self.change(next, token: token, on: true) }
        }

        private static func change(_ scene: UIWindowScene, token: UUID, on: Bool) {
            let key = ObjectIdentifier(scene)
            if on { scenes[key, default: []].insert(token) }
            else {
                scenes[key]?.remove(token)
                if scenes[key]?.isEmpty == true { scenes[key] = nil }
            }
            // Wait until the presenting controller is in place (or gone) before asking UIKit.
            Task { @MainActor [weak scene] in
                guard let scene, let window = scene.windows.first(where: \.isKeyWindow) else { return }
                var controller = window.rootViewController
                while let viewController = controller {
                    viewController.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = viewController.presentedViewController
                }
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: supported(for: window)))
            }
        }
    }
}

private struct PreviewWebView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor @Observable
final class InlineVisualVisibility {
    var visible = false
}

/// The inline view owns only its visible document. Size messages come from the wrapper, never from layout proposals.
struct InlineInteractiveVisual: View {
    let source: InlineVisualSource
    let scheme: ColorScheme
    let theme: CardStyleKit.Theme
    let visible: Bool
    var reservedHeight: CGFloat? = nil
    var controls: InlineWidgetControlState? = nil

    @Environment(\.openURL) private var openURL
    @State private var page: OfflineWebPreview?
    @State private var height: CGFloat?
    @State private var documentMeasured = false
    @State private var documentLoaded = false
    @State private var showingLink = false
    @State private var link: URL?
    @State private var failed = false
    @State private var pendingHeight: CGFloat?
    @State private var heightUpdate: Task<Void, Never>?

    private var layoutHeight: CGFloat { height ?? reservedHeight ?? Ink.Bar.height }
    private var documentReady: Bool { documentLoaded && documentMeasured }

    var body: some View {
        let shouldLoad = visible && controls?.expanded != true
        ZStack(alignment: .leading) {
            if let page, !failed {
                PreviewWebView(view: page.view)
                    .frame(height: layoutHeight)
                    .clipped()
                    .opacity(documentReady ? 1 : 0)
                    .allowsHitTesting(documentReady)
                    .accessibilityHidden(!documentReady)
            }
            if failed || !documentReady {
                Label(L.t(failed ? "interactivePreview.unavailable" : "loading.generic"),
                      systemImage: "chart.xyaxis.line")
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
                    .frame(minHeight: layoutHeight, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(theme.signature)|\(shouldLoad)") {
            unload()
            guard shouldLoad else { return }
            let prepared = await Task.detached(priority: .userInitiated) {
                PreparedPreview.makeInline(source, theme: theme, fitsChat: true)
            }.value
            let rules = await PreviewRules.get()
            guard !Task.isCancelled else { return }
            guard let prepared, let rules else { failed = true; return }
            let next = OfflineWebPreview(prepared, rules: rules, muted: true)
            next.configureInline(scheme: scheme, onHeight: acceptHeight)
            next.configureControls(controls)
            next.onExternalLink = { url in link = url; showingLink = true }
            page = next
            // Give WebKit its real viewport width even before the first height report.
            let loaded = await next.load()
            guard !Task.isCancelled, page === next else { next.stop(); return }
            documentLoaded = loaded
            if !loaded { failed = true }
            if loaded && !documentMeasured {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, page === next, !documentMeasured { failed = true }
            }
        }
        .onDisappear { unload() }
        .confirmationDialog(L.t("visualFigure.openExternalLink"), isPresented: $showingLink, titleVisibility: .visible) {
            if let link {
                Button(L.t("visualFigure.openExternalLink")) { openURL(link) }
            }
            Button(L.t("actions.cancel"), role: .cancel) {}
        } message: {
            if let link { Text(link.absoluteString) }
        }
    }

    private func acceptHeight(_ value: CGFloat) {
        guard value.isFinite, value > 20 else { return }
        pendingHeight = min(CGFloat(PreparedPreview.inlineHeightLimit), ceil(value))
        guard heightUpdate == nil else { return }
        heightUpdate = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            heightUpdate = nil
            guard let pendingHeight else { return }
            if abs((height ?? 0) - pendingHeight) > 1 { height = pendingHeight }
            documentMeasured = true
        }
    }

    private func unload() {
        page?.stop()
        page?.detachInlineCallbacks()
        page = nil
        heightUpdate?.cancel()
        heightUpdate = nil
        pendingHeight = nil
        documentMeasured = false
        documentLoaded = false
        failed = false
    }
}

/// Full-screen live interactive sandbox page for an in-memory inline `SVG`, `HTML`, or `Mermaid` visual,
/// supporting pinch-zoom, sliders/tabs, automatic landscape rotation, source view, and one-tap copy.
struct InteractiveInlinePreviewPage: View {
    let source: InlineVisualSource
    let title: String
    var controls: InlineWidgetControlState? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var web: OfflineWebPreview?
    @State private var ready = false
    @State private var failed = false
    @State private var showingSource = false

    var body: some View {
        let resolved = CardStyleKit.Theme.visualScheme(fallback: scheme)
        let theme = CardStyleKit.Theme.visualTheme(scheme: resolved)
        NavigationStack {
            ZStack {
                if showingSource {
                    ScrollView {
                        Text(source.source)
                            .font(Ink.code)
                            .foregroundStyle(Ink.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Ink.Space.page)
                    }
                    .background(Ink.paper.ignoresSafeArea())
                } else {
                    if let web {
                        PreviewWebView(view: web.view)
                            .opacity(ready ? 1 : 0)
                            .ignoresSafeArea(edges: .bottom)
                    }
                    if failed {
                        Text(L.t("interactivePreview.unavailable"))
                            .font(Ink.secondary)
                            .foregroundStyle(Ink.inkSoft)
                            .padding(Ink.Space.page)
                    } else if !ready {
                        ProgressView(L.t("loading.generic"))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.paper.ignoresSafeArea())
            .background { InteractivePreviewRotation() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(L.t(showingSource ? "visualFigure.chart" : "visualFigure.source")) {
                        Haptics.light()
                        showingSource.toggle()
                    }
                    Button(L.t("actions.copy"), systemImage: "doc.on.doc") {
                        ClipboardFeedback.copy(source.source)
                    }
                    Button(L.t("actions.done")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(resolved)
        .onAppear { controls?.expanded = true }
        .task(id: "\(source.contentHash)|\(theme.signature)") {
            web?.detachControlState()
            web?.stop()
            web = nil
            ready = false
            failed = false
            let prepared = await Task.detached(priority: .userInitiated) {
                PreparedPreview.makeInline(source, theme: theme)
            }.value
            let rules = await PreviewRules.get()
            guard !Task.isCancelled else { return }
            guard let prepared, let rules else { failed = true; return }
            let page = OfflineWebPreview(prepared, rules: rules)
            page.view.overrideUserInterfaceStyle = resolved == .dark ? .dark : .light
            page.configureControls(controls)
            web = page
            let loaded = await page.load()
            guard !Task.isCancelled, web === page else { page.stop(); return }
            ready = loaded
            failed = !loaded
        }
        .onDisappear {
            web?.detachControlState()
            web?.stop()
            web = nil
            controls?.expanded = false
        }
    }
}
