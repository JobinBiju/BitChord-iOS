import Foundation
import Combine
import AuthenticationServices
import CryptoKit
import Security
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum YouTubeAccountError: LocalizedError {
    case setup, invalidCallback, permission, expired, response, service(Int), keychain(OSStatus), browser
    var errorDescription: String? {
        switch self {
        case .setup: return "Paste the iOS OAuth client ID from your Google project, ending in .apps.googleusercontent.com. An API key will not work."
        case .invalidCallback: return "Google sign-in could not be verified. Please try again."
        case .permission: return "Playlist access was not granted. Sign in again and allow read-only access to your YouTube account."
        case .expired: return "Your Google connection expired or was removed. Sign in again to load your playlists."
        case .response: return "Google returned a response BitChord could not read. Please try again."
        case .service(403): return "Google could not load playlists. Enable YouTube Data API v3 in your Google project and check its quota and test users."
        case .service(let code): return "Google is unavailable (\(code)). Please try again."
        case .keychain(let status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            return "BitChord could not access its secure sign-in storage. \(reason) (\(status))"
        case .browser: return "The sign-in window could not open. Close other sign-in windows and try again."
        }
    }
}

struct GoogleAuthorizationRequest {
    static let scope = "https://www.googleapis.com/auth/youtube.readonly"
    let clientID: String
    let state: String
    let verifier: String
    var callbackScheme: String { clientID.components(separatedBy: ".").reversed().joined(separator: ".") }
    var redirectURI: String { "\(callbackScheme):/oauthredirect" }

    init(clientID: String, state: String? = nil, verifier: String? = nil) throws {
        let value = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validClientID(value) else { throw YouTubeAccountError.setup }
        self.clientID = value
        self.state = try state ?? Self.randomValue()
        self.verifier = try verifier ?? Self.randomValue()
    }
    static func validClientID(_ value: String) -> Bool {
        value.range(of: #"^[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
    }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw YouTubeAccountError.browser }
        return base64URL(Data(bytes))
    }
    var url: URL {
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope),
            .init(name: "state", value: state), .init(name: "code_challenge", value: Self.challenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account")
        ]
        return url.url!
    }
    func code(from url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == callbackScheme, components.host == nil,
              components.path == "/oauthredirect", components.fragment == nil else { throw YouTubeAccountError.invalidCallback }
        let items = components.queryItems ?? []
        func values(_ name: String) -> [String] { items.filter { $0.name == name }.compactMap(\.value) }
        guard items.filter({ $0.name == "state" }).count == 1, values("state") == [state] else { throw YouTubeAccountError.invalidCallback }
        if values("error") == ["access_denied"] { throw YouTubeAccountError.permission }
        guard !items.contains(where: { $0.name == "error" }), items.filter({ $0.name == "code" }).count == 1,
              values("code").count == 1, let code = values("code").first, !code.isEmpty else {
            throw YouTubeAccountError.invalidCallback
        }
        return code
    }
}

@MainActor protocol GoogleAuthorizing {
    func authorize(_ request: GoogleAuthorizationRequest) async throws -> URL
    func cancel()
}

@MainActor final class GoogleBrowserSignIn: NSObject, GoogleAuthorizing, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var attemptID: UUID?
    private var continuation: CheckedContinuation<URL, Error>?
    func authorize(_ request: GoogleAuthorizationRequest) async throws -> URL {
        guard session == nil else { throw YouTubeAccountError.browser }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let attemptID = UUID()
            self.attemptID = attemptID
            let session = ASWebAuthenticationSession(url: request.url, callbackURLScheme: request.callbackScheme) { [weak self] url, error in
                Task { @MainActor in
                    guard self?.attemptID == attemptID else { return }
                    if let url { self?.finish(.success(url)) }
                    else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { self?.finish(.failure(CancellationError())) }
                    else { self?.finish(.failure(YouTubeAccountError.browser)) }
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failure(YouTubeAccountError.browser)) }
        }
    }
    func cancel() { session?.cancel(); finish(.failure(CancellationError())) }
    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil; session = nil; attemptID = nil
        pending?.resume(with: result)
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        #else
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        #endif
    }
}

struct GoogleCredentials: Codable {
    let clientID: String
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date
}

@MainActor protocol GoogleCredentialStorage {
    func read() throws -> GoogleCredentials?
    func write(_ credentials: GoogleCredentials) throws
    func remove() throws
}

/// Tokens never enter UserDefaults, library.json, screenshots, or logs.
@MainActor struct GoogleKeychain: GoogleCredentialStorage {
    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "BitChord").youtube.oauth",
         kSecAttrAccount as String: account]
    }
    func read() throws -> GoogleCredentials? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw YouTubeAccountError.keychain(status) }
        return try JSONDecoder().decode(GoogleCredentials.self, from: data)
    }
    func write(_ credentials: GoogleCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw YouTubeAccountError.keychain(status) }
    }
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw YouTubeAccountError.keychain(status) }
    }
}

struct YouTubePlaylist: Decodable, Identifiable {
    struct Snippet: Decodable { let title: String }
    struct Details: Decodable { let itemCount: Int }
    let id: String
    let snippet: Snippet
    let contentDetails: Details
    var url: URL {
        var components = URLComponents(string: "https://music.youtube.com/playlist")!
        components.queryItems = [.init(name: "list", value: id)]
        return components.url!
    }
}

struct YouTubePlaylistPage: Decodable {
    let items: [YouTubePlaylist]
    let nextPageToken: String?
}

struct GoogleAccountAPI {
    var send: (URLRequest) async throws -> (Data, HTTPURLResponse)
    static var live: Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        return Self { request in
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw YouTubeAccountError.response }
            return (data, response)
        }
    }
    static func form(_ values: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return Data(values.keys.sorted().map { key in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(values[key]!.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&").utf8)
    }
    func tokens(clientID: String, values: [String: String], previousRefreshToken: String? = nil) async throws -> GoogleCredentials {
        var fields = values; fields["client_id"] = clientID
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(fields)
        let (data, response) = try await send(request)
        if response.statusCode == 400,
           let error = try? JSONDecoder().decode(OAuthFailure.self, from: data), error.error == "invalid_grant" { throw YouTubeAccountError.expired }
        guard response.statusCode == 200 else { throw YouTubeAccountError.service(response.statusCode) }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard !token.access_token.isEmpty, token.token_type.lowercased() == "bearer", token.expires_in > 0 else { throw YouTubeAccountError.response }
        if let scope = token.scope, !scope.split(separator: " ").contains(Substring(GoogleAuthorizationRequest.scope)) { throw YouTubeAccountError.permission }
        return GoogleCredentials(clientID: clientID, accessToken: token.access_token,
                                 refreshToken: token.refresh_token ?? previousRefreshToken,
                                 expiresAt: Date().addingTimeInterval(token.expires_in))
    }
    func playlists(token: String, page: String? = nil) async throws -> YouTubePlaylistPage {
        var url = URLComponents(string: "https://www.googleapis.com/youtube/v3/playlists")!
        url.queryItems = [.init(name: "part", value: "snippet,contentDetails"), .init(name: "mine", value: "true"), .init(name: "maxResults", value: "50")]
        if let page { url.queryItems?.append(.init(name: "pageToken", value: page)) }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await send(request)
        if response.statusCode == 401 { throw YouTubeAccountError.expired }
        guard response.statusCode == 200 else { throw YouTubeAccountError.service(response.statusCode) }
        return try JSONDecoder().decode(YouTubePlaylistPage.self, from: data)
    }
    func revoke(_ token: String) async throws {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(["token": token])
        let (_, response) = try await send(request)
        guard response.statusCode == 200 else { throw YouTubeAccountError.service(response.statusCode) }
    }
    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: TimeInterval
        let token_type: String
        let scope: String?
    }
    private struct OAuthFailure: Decodable { let error: String }
}

@MainActor final class YouTubeAccount: ObservableObject {
    @Published var clientID: String
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var signingIn = false
    @Published private(set) var playlists: [YouTubePlaylist] = []
    @Published private(set) var nextPage: String?
    @Published private(set) var loaded = false
    @Published private(set) var error: String?
    @Published private(set) var status: String?
    private let configurationURL: URL
    private let vault: any GoogleCredentialStorage
    private let browser: any GoogleAuthorizing
    private let api: GoogleAccountAPI
    private var credentials: GoogleCredentials?
    private var restored = false
    var configured: Bool { GoogleAuthorizationRequest.validClientID(clientID.trimmingCharacters(in: .whitespacesAndNewlines)) }

    init(directory: URL, vault: (any GoogleCredentialStorage)? = nil, browser: (any GoogleAuthorizing)? = nil, api: GoogleAccountAPI = .live) {
        configurationURL = directory.appendingPathComponent("youtube-connection.json")
        let saved = (try? Data(contentsOf: configurationURL)).flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) }
        clientID = saved?.clientID ?? ""
        self.vault = vault ?? GoogleKeychain(account: SHA256.hash(data: Data(directory.path.utf8)).map { String(format: "%02x", $0) }.joined())
        self.browser = browser ?? GoogleBrowserSignIn()
        self.api = api
    }
    private struct Configuration: Codable { let clientID: String }

    func restore() async {
        guard !restored, !busy else { return }
        restored = true
        // Unconfigured builds and isolated screenshots never open the user's Keychain.
        guard configured else { return }
        do {
            if let saved = try vault.read(), saved.clientID == clientID {
                credentials = saved; connected = true
                await refresh()
            }
        } catch { self.error = readable(error) }
    }
    func connect() async {
        guard !busy else { return }
        busy = true; signingIn = true; error = nil; status = nil
        defer { busy = false; signingIn = false }
        do {
            let request = try GoogleAuthorizationRequest(clientID: clientID)
            try FileManager.default.createDirectory(at: configurationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Configuration(clientID: request.clientID)).write(to: configurationURL, options: .atomic)
            clientID = request.clientID
            let callback = try await browser.authorize(request)
            signingIn = false
            let code = try request.code(from: callback)
            let tokens = try await api.tokens(clientID: clientID, values: ["grant_type": "authorization_code", "code": code, "redirect_uri": request.redirectURI, "code_verifier": request.verifier])
            try vault.write(tokens)
            credentials = tokens; connected = true; restored = true
            playlists = []; loaded = false; nextPage = nil
            try await loadPage()
        } catch is CancellationError { status = "Sign-in cancelled. You can still browse without an account." }
        catch { handle(error) }
    }
    func cancelSignIn() { if signingIn { browser.cancel() } }
    func refresh(more: Bool = false) async {
        guard !busy, connected else { return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        do { try await loadPage(more: more) }
        catch is CancellationError { }
        catch { handle(error) }
    }
    private func loadPage(more: Bool = false) async throws {
        guard var tokens = credentials else { throw YouTubeAccountError.expired }
        if tokens.expiresAt <= Date().addingTimeInterval(60) {
            guard let refreshToken = tokens.refreshToken else { throw YouTubeAccountError.expired }
            tokens = try await api.tokens(clientID: tokens.clientID, values: ["grant_type": "refresh_token", "refresh_token": refreshToken], previousRefreshToken: refreshToken)
            try vault.write(tokens)
            credentials = tokens
        }
        let cursor = more ? nextPage : nil
        let page = try await api.playlists(token: tokens.accessToken, page: cursor)
        try Task.checkCancellation()
        var seen = Set<String>()
        playlists = ((more ? playlists : []) + page.items).filter { seen.insert($0.id).inserted }
        nextPage = page.nextPageToken == cursor ? nil : page.nextPageToken
        loaded = true
    }
    func disconnect() async {
        guard !busy else { return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        do {
            try vault.remove()
            let token = credentials?.refreshToken ?? credentials?.accessToken
            credentials = nil; connected = false; playlists = []; nextPage = nil; loaded = false
            if let token {
                do { try await api.revoke(token) }
                catch { status = "Disconnected on this device. Google could not confirm removal; use Manage Google access to remove BitChord there too."; return }
            }
            status = "Disconnected. Your YouTube playlists have not been changed."
        } catch { self.error = readable(error) }
    }
    private func handle(_ error: Error) {
        if case YouTubeAccountError.expired = error {
            credentials = nil; connected = false; playlists = []; nextPage = nil; loaded = false
            do { try vault.remove() }
            catch { self.error = readable(error); return }
        }
        self.error = readable(error)
    }
    private func readable(_ error: Error) -> String {
        if let error = error as? YouTubeAccountError { return error.localizedDescription }
        if error is URLError { return "Couldn’t reach Google. Check your internet connection and try again." }
        if error is DecodingError { return YouTubeAccountError.response.localizedDescription }
        return "Couldn’t save the connection on this device. Please try again."
    }
}
