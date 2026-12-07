import AppKit
import AuthenticationServices

@MainActor
final class GoogleAuthorization: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var session: ASWebAuthenticationSession?
    private var signIn: GoogleSignIn?
    private(set) var error: Error?

    init(window: NSWindow) { self.window = window }

    func start(_ signIn: GoogleSignIn) throws {
        guard signIn.authorizationUrl.scheme == "https",
              signIn.authorizationUrl.host == "accounts.google.com" else {
            throw CatalogueAPI.Failure(text: "Adresse de connexion Google inattendue.")
        }
        self.signIn = signIn
        let request = ASWebAuthenticationSession(url: signIn.authorizationUrl, callbackURLScheme: "fauteuil-auth") {
            [weak self] url, error in
            Task { @MainActor in
                guard let self, self.session != nil else { return }
                if let error = error as? ASWebAuthenticationSessionError {
                    if error.code == .canceledLogin {
                        self.error = CancellationError()
                    } else {
                        do { try self.openSystemBrowser() }
                        catch { self.error = error }
                    }
                    return
                }
                if let error {
                    self.error = error
                    return
                }
                guard let url, url.host == "complete",
                      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      components.queryItems?.first(where: { $0.name == "state" })?.value == signIn.state else {
                    self.error = CatalogueAPI.Failure(text: "La réponse de Google ne correspond pas à cette connexion.")
                    return
                }
            }
        }
        request.presentationContextProvider = self
        session = request
        if !request.start() { try openSystemBrowser() }
    }

    private func openSystemBrowser() throws {
        let request = session
        session = nil
        request?.cancel()
        guard let signIn, NSWorkspace.shared.open(signIn.authorizationUrl) else {
            throw CatalogueAPI.Failure(text: "Impossible d’ouvrir la fenêtre de connexion Google.")
        }
    }

    func finish(returnToWindow: Bool) {
        let request = session
        session = nil
        signIn = nil
        request?.cancel()
        if returnToWindow && window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}
