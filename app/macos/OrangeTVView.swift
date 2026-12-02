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
                orangeBrowserButtons
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(season.palette.ink)
            .overlay(alignment: .bottom) { Rectangle().fill(season.palette.metal.opacity(0.3)).frame(height: 1) }
            ZStack {
                OrangeWebSurface(webView: browser.webView)
                if let failure = browser.failure {
                    VStack(spacing: 13) {
                        Text(failure).multilineTextAlignment(.center)
                        Button("Réessayer") { browser.open(section) }
                        Button("Continuer dans \(preferredBrowser.rawValue)") { openInBrowser(preferredBrowser) }
                    }
                    .padding(22).background(season.palette.ink, in: RoundedRectangle(cornerRadius: 9))
                } else if browser.loading {
                    ProgressView().accessibilityLabel("Ouverture de la TV d’Orange").allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
        .onAppear { browser.open(section) }
        .onChange(of: section) { browser.open($0) }
        .onDisappear { browser.suspend() }
        .alert("Impossible d’ouvrir le navigateur", isPresented: $browserLaunchFailed) {
            Button("OK", role: .cancel) {}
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
        let destination = section.url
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

    private(set) lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.isElementFullscreenEnabled = true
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
        failure = nil
        webView.load(URLRequest(url: section.url))
    }

    func retry(_ section: OrangeTVSection) {
        if failure != nil || webView.url == nil { open(section) }
        else { webView.reload() }
    }

    func suspend() {
        webView.stopLoading()
        webView.pauseAllMediaPlayback(completionHandler: nil)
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
        failure = nil
        loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webViewFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webViewFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { showFailure() }

    private func webViewFailure(_ error: Error) {
        if (error as? URLError)?.code != .cancelled { showFailure() }
    }

    private func showFailure() {
        loading = false
        failure = "La page Orange TV n’a pas pu être chargée."
    }
}
