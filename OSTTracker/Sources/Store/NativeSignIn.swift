// One competition sign-in attempt: `state` ties the callback to this request and
// the PKCE verifier makes the one-time code useless to anyone who intercepts it.

import CryptoKit
import Foundation

nonisolated struct NativeSignIn: Sendable {
    let state: String
    let codeVerifier: String

    init(state: String = NativeSignIn.randomToken(), codeVerifier: String = NativeSignIn.randomToken()) {
        self.state = state
        self.codeVerifier = codeVerifier
    }

    var codeChallenge: String {
        Self.base64URL(Data(SHA256.hash(data: Data(codeVerifier.utf8))))
    }

    /// Query for the website's `/login` page.
    var loginQuery: [URLQueryItem] {
        [
            URLQueryItem(name: "native", value: "1"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
    }

    /// The authorization code, unless the callback answers another attempt. A
    /// website from before `state` existed returns none; one that is returned
    /// must match.
    func code(from callback: URL) -> String? {
        guard callback.host == "competition",
              let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).allSatisfy({ $0.value == state }) else { return nil }
        return items.first(where: { $0.name == "code" })?.value
    }

    /// Trades the code for a session. A website from before PKCE refuses the
    /// unknown `codeVerifier` field without using the code up, so that one
    /// refusal is retried without it.
    @MainActor
    func exchange<Session>(
        code: String,
        send: @MainActor ([String: String]) async throws -> Session,
        status: (any Error) -> Int?
    ) async throws -> Session {
        do {
            return try await send(["code": code, "codeVerifier": codeVerifier])
        } catch {
            guard let status = status(error), Self.fieldRejectionStatuses.contains(status) else { throw error }
            return try await send(["code": code])
        }
    }

    private static let fieldRejectionStatuses: Set<Int> = [400, 404, 422]

    /// 32 random bytes from the system's secure generator: 43 URL-safe characters.
    private static func randomToken() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
