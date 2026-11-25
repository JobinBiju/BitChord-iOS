import Foundation

/// Isolated, deterministic OAuth checks: no real Google account, browser, or Keychain is used.
@MainActor enum YouTubeAccountChecks {
    struct Result: Codable { let step: String; let passed: Bool; let detail: String }
    static func run(directory: URL) async -> [Result] {
        var results: [Result] = []
        func record(_ step: String, _ passed: Bool, _ detail: String) {
            results.append(Result(step: step, passed: passed, detail: detail))
        }
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        record("Google PKCE", GoogleAuthorizationRequest.challenge(verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
               "S256 matches the RFC 7636 test vector.")
        let clientID = "123456789-bitchordtest.apps.googleusercontent.com"
        record("Google setup validation", GoogleAuthorizationRequest.validClientID(clientID) &&
               ["", "AIzaFakeAPIKey", "https://accounts.google.com", "123-x.apps.googleusercontent.com.evil", "123-x.apps.googleusercontent.com\n"].allSatisfy { !GoogleAuthorizationRequest.validClientID($0) },
               "Only an OAuth client ID is accepted; URLs and API keys cannot replace it.")
        do {
            let request = try GoogleAuthorizationRequest(clientID: clientID, state: "test-state", verifier: verifier)
            let random = try GoogleAuthorizationRequest(clientID: clientID)
            let valid = try request.code(from: URL(string: "\(request.redirectURI)?state=test-state&code=a%2Bb")!)
            let invalid = [
                "\(request.redirectURI)?state=wrong&code=a", "\(request.redirectURI)?code=a",
                "\(request.redirectURI)?state=test-state&state=test-state&code=a", "\(request.redirectURI)?state=test-state&state&code=a",
                "\(request.redirectURI)?state=test-state&code=a&code=b", "\(request.redirectURI)?state=test-state&code=a&code",
                "\(request.callbackScheme)://attacker/oauthredirect?state=test-state&code=a",
                "\(request.callbackScheme):/different?state=test-state&code=a", "https://attacker.invalid/?state=test-state&code=a"
            ]
            record("Google callback validation", valid == "a+b" && random.state.count >= 43 && random.verifier.count >= 43 && invalid.allSatisfy { (try? request.code(from: URL(string: $0)!)) == nil },
                   "Rejects wrong/missing/duplicate state, ambiguous codes, forged schemes and unexpected paths.")
            do {
                _ = try request.code(from: URL(string: "\(request.redirectURI)?state=test-state&error=access_denied")!)
                record("Google permission denial", false, "A denied authorization was accepted.")
            } catch YouTubeAccountError.permission { record("Google permission denial", true, "Denial is explained without claiming a connection.") }
        } catch { record("Google callback validation", false, "Authorization validation failed.") }

        let folder = directory.appendingPathComponent("google-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = MemoryVault()
        let browser = BrowserStub()
        let server = ServerStub()
        let api = GoogleAccountAPI { request in try server.respond(request) }
        let account = YouTubeAccount(directory: folder, vault: vault, browser: browser, api: api)
        account.clientID = clientID
        await account.connect()
        let form = server.requests.first(where: { $0.url?.path == "/token" })?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let query = browser.request.flatMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let requestedScope = query.first(where: { $0.name == "scope" })?.value
        record("Google connect and playlists", account.connected && account.loaded && account.playlists.map(\.id) == ["PL-one"] && account.nextPage == "page-two" && vault.value != nil && requestedScope == GoogleAuthorizationRequest.scope && form.contains("code_verifier=") && form.contains("grant_type=authorization_code"),
               "Code exchange saves credentials through secure-storage abstraction, requests read-only access and loads owned playlists.")
        let config = (try? String(contentsOf: folder.appendingPathComponent("youtube-connection.json"), encoding: .utf8)) ?? ""
        record("Google credential isolation", config.contains(clientID) && !config.contains("mock-access") && !config.contains("mock-refresh"),
               "Only the public client ID is written to the configuration file; no tokens are written there.")
        await account.refresh(more: true)
        let playlistRequest = server.requests.last
        record("Google playlist pagination", account.playlists.map(\.id) == ["PL-one", "PL-two"] && account.nextPage == nil && playlistRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer mock-access" && playlistRequest?.url?.query?.contains("pageToken=page-two") == true && playlistRequest?.url?.query?.contains("mock-access") == false,
               "Load more keeps unique playlists and sends the bearer token only in the Authorization header.")

        vault.value = GoogleCredentials(clientID: clientID, accessToken: "expired", refreshToken: "mock-refresh", expiresAt: .distantPast)
        let restored = YouTubeAccount(directory: folder, vault: vault, browser: browser, api: api)
        await restored.restore()
        record("Google session refresh", restored.connected && restored.loaded && vault.value?.refreshToken == "mock-refresh" && vault.value?.accessToken == "mock-access" && server.requests.contains(where: { String(data: $0.httpBody ?? Data(), encoding: .utf8)?.contains("grant_type=refresh_token") == true }),
               "An expired saved session refreshes before the API request and retains the refresh token when Google omits a replacement.")

        server.playlistStatus = 403
        await restored.refresh()
        record("Google API failure", restored.connected && restored.error?.contains("Enable YouTube Data API") == true && !restored.busy,
               "A disabled API/quota failure keeps the authenticated session and gives a retryable setup explanation.")
        server.playlistStatus = 401
        await restored.refresh()
        record("Google expired authorization", !restored.connected && restored.playlists.isEmpty && vault.value == nil && restored.error != nil,
               "Revoked authorization clears private account data and asks for sign-in again.")

        server.playlistStatus = 200
        browser.cancelled = true
        await restored.connect()
        record("Google sign-in cancellation", !restored.connected && !restored.busy && restored.error == nil && restored.status?.contains("cancelled") == true && vault.value == nil,
               "Cancelling leaves guest browsing available and never marks the account connected.")
        browser.cancelled = false
        vault.failWrite = true
        await restored.connect()
        record("Google secure-storage failure", !restored.connected && restored.error?.contains("secure sign-in storage") == true && vault.value == nil,
               "A failed Keychain write cannot create a successful-looking connection.")
        vault.failWrite = false
        server.tokenScope = "openid"
        await restored.connect()
        record("Google insufficient permission", !restored.connected && restored.error?.contains("not granted") == true,
               "Tokens without YouTube read permission are rejected before loading playlists.")
        server.tokenScope = GoogleAuthorizationRequest.scope
        await restored.connect()
        await restored.disconnect()
        record("Google disconnect", !restored.connected && restored.playlists.isEmpty && vault.value == nil && server.requests.last?.url?.path == "/revoke" && restored.status?.hasPrefix("Disconnected.") == true,
               "Disconnect clears secure storage and account data and revokes Google access.")

        await restored.connect()
        server.revokeFails = true
        await restored.disconnect()
        record("Google offline disconnect", !restored.connected && vault.value == nil && restored.status?.contains("Manage Google access") == true,
               "Failed remote revocation still disconnects locally and explains how to remove access at Google.")

        vault.value = GoogleCredentials(clientID: clientID, accessToken: "expired", refreshToken: "revoked", expiresAt: .distantPast)
        server.tokenInvalidGrant = true
        let revoked = YouTubeAccount(directory: folder, vault: vault, browser: browser, api: api)
        await revoked.restore()
        record("Google revoked refresh token", !revoked.connected && vault.value == nil && revoked.error?.contains("expired or was removed") == true,
               "invalid_grant discards the stale session instead of retrying indefinitely.")
        return results
    }

    private final class MemoryVault: GoogleCredentialStorage {
        var value: GoogleCredentials?
        var failWrite = false
        func read() throws -> GoogleCredentials? { value }
        func write(_ credentials: GoogleCredentials) throws {
            if failWrite { throw YouTubeAccountError.keychain(-1) }
            value = credentials
        }
        func remove() throws { value = nil }
    }
    private final class BrowserStub: GoogleAuthorizing {
        var request: GoogleAuthorizationRequest?
        var cancelled = false
        func authorize(_ request: GoogleAuthorizationRequest) async throws -> URL {
            self.request = request
            if cancelled { throw CancellationError() }
            return URL(string: "\(request.redirectURI)?state=\(request.state)&code=mock-code")!
        }
        func cancel() { cancelled = true }
    }
    private final class ServerStub {
        var requests: [URLRequest] = []
        var playlistStatus = 200
        var tokenScope = GoogleAuthorizationRequest.scope
        var tokenInvalidGrant = false
        var revokeFails = false
        func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            var status = 200
            var body = "{}"
            switch request.url!.path {
            case "/token":
                if tokenInvalidGrant { status = 400; body = #"{"error":"invalid_grant"}"# }
                else {
                    let refresh = String(data: request.httpBody ?? Data(), encoding: .utf8)?.contains("grant_type=refresh_token") == true
                    body = "{\"access_token\":\"mock-access\",\"token_type\":\"Bearer\",\"expires_in\":3600,\"scope\":\"\(tokenScope)\"\(refresh ? "" : ",\"refresh_token\":\"mock-refresh\"")}"
                }
            case "/youtube/v3/playlists":
                status = playlistStatus
                let more = request.url!.query?.contains("pageToken=page-two") == true
                body = more ? #"{"items":[{"id":"PL-one","snippet":{"title":"Repeated"},"contentDetails":{"itemCount":2}},{"id":"PL-two","snippet":{"title":"Second playlist"},"contentDetails":{"itemCount":1}}]}"# : #"{"items":[{"id":"PL-one","snippet":{"title":"My playlist"},"contentDetails":{"itemCount":2}}],"nextPageToken":"page-two"}"#
            case "/revoke": if revokeFails { throw URLError(.notConnectedToInternet) }
            default: throw YouTubeAccountError.response
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}
