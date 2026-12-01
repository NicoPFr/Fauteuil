import AppKit
import AuthenticationServices

@MainActor
final class GoogleAuthorization: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var session: ASWebAuthenticationSession?
    private(set) var error: Error?

    init(window: NSWindow) { self.window = window }

    func start(_ signIn: GoogleSignIn) throws {
        guard signIn.authorizationUrl.scheme == "https",
              signIn.authorizationUrl.host == "accounts.google.com" else {
            throw CatalogueAPI.Failure(text: "Adresse de connexion Google inattendue.")
        }
        let request = ASWebAuthenticationSession(url: signIn.authorizationUrl, callbackURLScheme: "fauteuil-auth") { [weak self] url, error in
            Task { @MainActor in
                guard let self, self.session != nil else { return }
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    self.error = CancellationError()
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
        guard request.start() else {
            throw CatalogueAPI.Failure(text: "Impossible de démarrer la connexion Google avec macOS.")
        }
    }

    func finish(returnToWindow: Bool) {
        let request = session
        session = nil
        request?.cancel()
        if returnToWindow && window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}
