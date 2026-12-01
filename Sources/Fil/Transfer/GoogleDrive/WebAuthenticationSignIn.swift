import Foundation

#if os(macOS)
import AppKit
import AuthenticationServices

/// La page de Google dans la feuille d'authentification du système, avec les cookies du navigateur :
/// un compte déjà ouvert dans Safari n'a qu'à confirmer. Fil ne voit que l'adresse de retour.
struct WebAuthenticationSignIn: GoogleSignInPresenting {
    func present(_ url: URL, callbackScheme: String) async throws -> URL {
        let run = await WebAuthenticationRun()
        return try await withTaskCancellationHandler {
            try await run.start(url, callbackScheme: callbackScheme)
        } onCancel: {
            Task { @MainActor in run.cancel() }
        }
    }
}

@MainActor
private final class WebAuthenticationRun: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var cancelled = false

    func start(_ url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            guard !cancelled else { return continuation.resume(throwing: CancellationError()) }
            let handler = Self.handler(continuation)
            let session: ASWebAuthenticationSession
            if #available(macOS 14.4, *) {
                session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme), completionHandler: handler)
            } else {
                session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme, completionHandler: handler)
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() {
                continuation.resume(throwing: ProviderError.server("La page de Google n'a pas pu s'ouvrir. Réessaie depuis l'application Fil installée."))
            }
        }
    }

    func cancel() {
        cancelled = true
        session?.cancel()
    }

    /// Hors de l'acteur principal : le système peut rappeler depuis un autre fil.
    nonisolated private static func handler(_ continuation: CheckedContinuation<URL, Error>) -> ASWebAuthenticationSession.CompletionHandler {
        { callback, error in
            if let callback {
                continuation.resume(returning: callback)
            } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: error ?? ProviderError.server("La page de Google s'est fermée sans réponse."))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        }
    }
}
#endif
