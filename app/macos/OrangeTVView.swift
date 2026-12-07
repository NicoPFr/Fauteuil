import AppKit
import SwiftUI
import WebKit

enum OrangeTVSection: String, CaseIterable, Identifiable {
    case live = "En direct", replay = "Replay", recordings = "Enregistrements"

    var id: Self { self }

    var url: URL {
        let path: String
        switch self {
        case .live: path = "/en-direct/programmes-en-cours"
        case .replay: path = "/replay"
        case .recordings: path = "/enregistreur"
        }
        return URL(string: "https://tv.orange.fr" + path)!
    }
}

private enum OrangeTVBrowserApp: String, CaseIterable, Identifiable {
    case safari = "Safari", firefox = "Firefox"

    var id: Self { self }
    var applicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: self == .safari ? "com.apple.Safari" : "org.mozilla.firefox")
    }
}

struct OrangeTVView: View {
    @ObservedObject var capture: OrangeCapture
    @Environment(\.cinemaSeason) private var season
    @StateObject private var browser = OrangeTVBrowser()
    @State private var section = OrangeTVSection.recordings
    @AppStorage("orangeTV.browser") private var preferredBrowser = OrangeTVBrowserApp.safari
    @State private var browserLaunchFailed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).help("Page Orange précédente").accessibilityLabel("Page Orange précédente")
                Button { browser.retry(section) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Actualiser Orange TV").accessibilityLabel("Actualiser Orange TV")
                Picker("Service Orange", selection: $section) {
                    ForEach(OrangeTVSection.allCases) { entry in Text(entry.rawValue).tag(entry) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 345)
                Spacer(minLength: 0)
                captureButton
                orangeBrowserButtons
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(season.palette.ink)
            .overlay(alignment: .bottom) { Rectangle().fill(season.palette.metal.opacity(0.3)).frame(height: 1) }
            ZStack {
                OrangeWebSurface(webView: browser.webView)
                if let failure = browser.failure {
                    VStack(spacing: 13) {
                        Text(failure).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        Button("Réessayer") { browser.retry(section) }
                        Button("Continuer dans \(preferredBrowser.rawValue)") { openInBrowser(preferredBrowser) }
                    }
                    .padding(22).frame(maxWidth: 360)
                    .background(season.palette.ink, in: RoundedRectangle(cornerRadius: 9))
                    .padding(12)
                } else if browser.loading {
                    ProgressView().accessibilityLabel("Ouverture de la TV d’Orange").allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            captureStatus
        }
        .onAppear { browser.open(section) }
        .onChange(of: section) { capture.stop(); browser.open($0) }
        .onChange(of: browser.loading) { if $0 { capture.stop() } }
        .onChange(of: browser.failure) { if $0 != nil { capture.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { event in
            guard let window = event.object as? NSWindow, window === browser.webView.window,
                  !window.occlusionState.contains(.visible) else { return }
            // WebKit can stop drawing the video once no part of the window remains visible.
            capture.stop(notice: "Capture arrêtée car la fenêtre était masquée.")
        }
        .onDisappear { capture.stop(); browser.suspend() }
        .alert("Impossible d’ouvrir le navigateur", isPresented: $browserLaunchFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private var captureButton: some View {
        if #available(macOS 15, *) {
            let active = capture.phase != .idle
            let title = active ? "Arrêter" : "Enregistrer"
            let icon = active ? "stop.circle.fill" : "record.circle"
            Button {
                if active { capture.stop() }
                else { capture.start(window: browser.webView.window) }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label(title, systemImage: icon).fixedSize()
                    Image(systemName: icon).font(.system(size: 17))
                }
                .foregroundStyle(active ? Color.red : season.palette.ribbon)
            }
            .accessibilityLabel(title).help(active ? "Arrêter et enregistrer le MP4" : "Enregistrer la fenêtre et son audio")
            .disabled(capture.phase == .finishing || (!active && (browser.loading || browser.failure != nil
                       || browser.webView.url?.host != "tv.orange.fr")))
        } else {
            Image(systemName: "record.circle").foregroundStyle(.secondary)
                .help("La capture nécessite macOS 15 ou ultérieur.")
        }
    }

    @ViewBuilder private var captureStatus: some View {
        if capture.phase != .idle || capture.notice != nil || capture.savedFile != nil {
            HStack(spacing: 8) {
                switch capture.phase {
                case .starting, .finishing:
                    ProgressView().controlSize(.small)
                    Text(capture.phase == .starting ? "Démarrage de la capture" : "Enregistrement du fichier")
                    Spacer(minLength: 0)
                case .recording:
                    Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Color.red)
                    Text("Capture en cours")
                    if let start = capture.startedAt { Text(start, style: .timer).monospacedDigit() }
                    Spacer(minLength: 4)
                    Text("Garde une partie de la fenêtre visible.").foregroundStyle(.secondary)
                case .idle:
                    Text(capture.notice ?? "Capture enregistrée")
                    if let file = capture.savedFile {
                        Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    Spacer(minLength: 0)
                }
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(season.palette.ink)
        }
    }

    private var orangeBrowserButtons: some View {
        HStack(spacing: 4) {
            Button { openInBrowser(preferredBrowser) } label: {
                ViewThatFits(in: .horizontal) {
                    Label(preferredBrowser.rawValue, systemImage: "arrow.up.right.square").fixedSize()
                    Image(systemName: "arrow.up.right.square")
                }
            }
            .help("Ouvrir cette rubrique dans \(preferredBrowser.rawValue) avec sa session")
            .accessibilityLabel("Ouvrir dans \(preferredBrowser.rawValue)")
            Menu {
                ForEach(OrangeTVBrowserApp.allCases) { app in
                    Button("Ouvrir dans \(app.rawValue)") {
                        preferredBrowser = app
                        openInBrowser(app)
                    }.disabled(app.applicationURL == nil)
                }
            } label: { Text("Navigateur") }
            .menuStyle(.borderlessButton).labelsHidden().fixedSize()
        }
    }

    private func openInBrowser(_ app: OrangeTVBrowserApp) {
        guard let application = app.applicationURL else { browserLaunchFailed = true; return }
        let destination = browser.handoffURL(section)
        Task {
            do {
                // Hand off a public Orange URL. The browser handles its own login and profile.
                _ = try await NSWorkspace.shared.open([destination], withApplicationAt: application,
                                                      configuration: NSWorkspace.OpenConfiguration())
            } catch { browserLaunchFailed = true }
        }
    }
}

private struct OrangeWebSurface: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

@MainActor
final class OrangeTVBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var failure: String?
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false

    private var backObservation: NSKeyValueObservation?
    private var pageDeadline: Task<Void, Never>?
    private var playbackDeadline: Task<Void, Never>?
    private weak var activeNavigation: WKNavigation?
    private var isActive = false
    private var playbackFailed = false

    private(set) lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.isElementFullscreenEnabled = true
        // Orange enables HLS and FairPlay for the Safari/WebKit media path.
        let safariVersion = OrangeTVBrowserApp.safari.applicationURL.flatMap(Bundle.init(url:))?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        configuration.applicationNameForUserAgent = Self.safariProduct(version: safariVersion)
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let pageObserver = WKUserScript(source: OrangePlaybackObserver.script, injectionTime: .atDocumentStart,
                                        forMainFrameOnly: true, in: .defaultClient)
        configuration.userContentController.addUserScript(pageObserver)
        configuration.userContentController.add(OrangePlaybackObserver(browser: self),
                                                 contentWorld: .defaultClient, name: "orangePlayback")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        backObservation = view.observe(\.canGoBack, options: [.new]) { [weak self] _, changes in
            guard let available = changes.newValue else { return }
            Task { @MainActor in self?.canGoBack = available }
        }
        return view
    }()

    func open(_ section: OrangeTVSection) {
        isActive = true
        failure = nil
        webView.load(URLRequest(url: section.url))
    }

    func retry(_ section: OrangeTVSection) {
        if webView.url == nil || (failure != nil && !playbackFailed) { open(section) }
        else { webView.reload() }
    }

    func suspend() {
        isActive = false
        cancelDeadlines()
        webView.stopLoading()
        webView.pauseAllMediaPlayback(completionHandler: nil)
    }

    static func safariProduct(version: String?) -> String {
        let version = version.flatMap { $0.range(of: #"^\d+(?:\.\d+){1,2}$"#, options: .regularExpression) == nil ? nil : $0 }
        return "Version/\(version ?? "16.0") Safari/605.1.15"
    }

    func handoffURL(_ section: OrangeTVSection) -> URL {
        Self.handoffURL(loading || (failure != nil && !playbackFailed) ? nil : webView.url, section: section)
    }

    static func handoffURL(_ current: URL?, section: OrangeTVSection) -> URL {
        guard let current, allows(current, topLevel: true), current.host == "tv.orange.fr",
              var components = URLComponents(url: current, resolvingAgainstBaseURL: false),
              ["/enregistreur", "/en-direct", "/replay"].contains(where: {
                  components.path == $0 || components.path.hasPrefix($0 + "/")
              }) else { return section.url }
        // The receiving browser authenticates the page using its own session.
        components.query = nil
        components.fragment = nil
        return components.url ?? section.url
    }

    static func allows(_ url: URL, topLevel: Bool) -> Bool {
        if !topLevel && url.absoluteString == "about:blank" { return true }
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return !topLevel || host == "orange.fr" || host.hasSuffix(".orange.fr")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let topLevel = action.targetFrame?.isMainFrame != false
        let allowed = action.request.url.map { Self.allows($0, topLevel: topLevel) } ?? false
        if !allowed, topLevel, loading, action.navigationType == .other { showFailure() }
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            showFailure()
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url, Self.allows(url, topLevel: true) {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        cancelDeadlines()
        activeNavigation = navigation
        failure = nil
        playbackFailed = false
        loading = true
        pageDeadline = Task { [weak self, weak webView, weak navigation] in
            do { try await Task.sleep(for: .seconds(18)) } catch { return }
            guard let self, activeNavigation === navigation, loading else { return }
            webView?.stopLoading()
            showFailure("La page Orange TV met trop de temps à répondre.")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard activeNavigation === navigation else { return }
        pageDeadline?.cancel()
        pageDeadline = nil
        loading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if activeNavigation === navigation { webViewFailure(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if activeNavigation === navigation { webViewFailure(error) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { showFailure() }

    private func webViewFailure(_ error: Error) {
        if (error as? URLError)?.code != .cancelled { showFailure() }
    }

    fileprivate func playbackChanged(_ event: OrangePlaybackObserver.Event) {
        guard isActive else { return }
        switch event {
        case .waiting:
            guard playbackDeadline == nil else { return }
            playbackDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(16)) } catch { return }
                self?.showFailure("La lecture Orange TV n’a pas démarré.", duringPlayback: true)
            }
        case .playing, .stopped:
            playbackDeadline?.cancel()
            playbackDeadline = nil
            if event == .playing && !loading { failure = nil }
        case .failed:
            showFailure("Orange TV n’a pas pu lire cette vidéo.", duringPlayback: true)
        }
    }

    private func cancelDeadlines() {
        pageDeadline?.cancel()
        pageDeadline = nil
        playbackDeadline?.cancel()
        playbackDeadline = nil
    }

    private func showFailure(_ message: String = "La page Orange TV n’a pas pu être chargée.", duringPlayback: Bool = false) {
        cancelDeadlines()
        loading = false
        playbackFailed = duringPlayback
        failure = message
    }
}

@MainActor
private final class OrangePlaybackObserver: NSObject, WKScriptMessageHandler {
    enum Event: String { case waiting, playing, stopped, failed }

    weak var browser: OrangeTVBrowser?

    init(browser: OrangeTVBrowser) { self.browser = browser }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == "tv.orange.fr",
              let value = message.body as? String, let event = Event(rawValue: value) else { return }
        browser?.playbackChanged(event)
    }

    // Send playback states only. The page retains control of the stream and authorization.
    static let script = """
    if (location.hostname === 'tv.orange.fr') {
        let activeVideo;
        const states = {play: 'waiting', waiting: 'waiting', stalled: 'waiting', playing: 'playing',
                        pause: 'stopped', ended: 'stopped', error: 'failed'};
        for (const [type, state] of Object.entries(states)) {
            document.addEventListener(type, event => {
                if (!(event.target instanceof HTMLVideoElement)) return;
                if (type === 'play') activeVideo = event.target;
                if (event.target !== activeVideo) return;
                webkit.messageHandlers.orangePlayback.postMessage(state);
                if (state === 'stopped' || state === 'failed') activeVideo = undefined;
            }, true);
        }
    }
    """
}
