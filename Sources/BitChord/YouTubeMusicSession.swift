// Account/session behavior adapted from BitChord's YtMusicLoginScreen and AccountSessions. GPL-3.0.
import Foundation
import Combine
import CryptoKit
import Security
import WebKit
import SwiftUI

struct YouTubeCookie: Codable, Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var secure: Bool
    var expires: Date?
    init(_ cookie: HTTPCookie) {
        name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
        secure = cookie.isSecure; expires = cookie.expiresDate
    }
    var cookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path, .secure: secure ? "TRUE" : "FALSE"]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)
    }
}

struct YouTubeMusicSession: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var avatarURL: String?
    var cookies: [YouTubeCookie]
    var authUser: String
    var pageID: String?
    var dataSyncID: String?
    var visitorData: String?
    var clientVersion: String?
    var cookieHeader: String {
        var names = Set<String>()
        return cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return (domain == "youtube.com" || domain == "music.youtube.com") && (cookie.expires ?? .distantFuture) > Date() && names.insert(cookie.name).inserted
        }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
    func authorization(origin: String, now: Date = Date()) -> String? {
        let eligible = cookies.filter {
            let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return ($0.expires ?? .distantFuture) > now && (domain == "youtube.com" || domain == "music.youtube.com")
        }
        guard let secret = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID"].compactMap({ name in eligible.first { $0.name == name }?.value }).first else { return nil }
        let timestamp = Int(now.timeIntervalSince1970)
        let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(secret) \(origin)".utf8)).map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(digest)"
    }
}

@MainActor protocol MusicSessionVault {
    func read(key: String) throws -> Data?
    func write(_ data: Data, key: String) throws
    func legacyEntries() throws -> [(key: String, data: Data, modified: Date)]
}

@MainActor private struct MusicSessionKeychain: MusicSessionVault {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "BitChord").youtube.music.sessions"]
    }
    func read(key: String) throws -> Data? {
        var request = query
        request[kSecAttrAccount as String] = key
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw YouTubeAccountError.keychain(status) }
        return data
    }
    func write(_ data: Data, key: String) throws {
        var request = query; request[kSecAttrAccount as String] = key
        var status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            request[kSecValueData as String] = data
            request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw YouTubeAccountError.keychain(status) }
    }
    func legacyEntries() throws -> [(key: String, data: Data, modified: Date)] {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let entries = result as? [[String: Any]] else { throw YouTubeAccountError.keychain(status) }
        return entries.compactMap { entry in
            guard let key = entry[kSecAttrAccount as String] as? String,
                  key.count == 64, key.allSatisfy({ $0.isHexDigit }),
                  let data = entry[kSecValueData as String] as? Data else { return nil }
            return (key, data, entry[kSecAttrModificationDate as String] as? Date ?? .distantPast)
        }
    }
}

@MainActor final class YouTubeSessionStore: ObservableObject {
    @Published private(set) var sessions: [YouTubeMusicSession] = []
    @Published private(set) var selectedID: String?
    @Published var error: String?
    private let storageKey: String
    private let vault: any MusicSessionVault
    var current: YouTubeMusicSession? { sessions.first { $0.id == selectedID } }
    var connected: Bool { current != nil }
    struct Saved: Codable { var sessions: [YouTubeMusicSession]; var selectedID: String? }
    nonisolated static var primaryDirectory: URL {
        LibraryStorage.defaultDirectory()
    }
    nonisolated static func legacyKey(for directory: URL) -> String {
        SHA256.hash(data: Data(directory.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func key(for directory: URL, primary: URL = primaryDirectory) -> String {
        directory.standardizedFileURL == primary.standardizedFileURL ? "default-library.v1" : "isolated.\(legacyKey(for: directory))"
    }
    init(directory: URL, vault: (any MusicSessionVault)? = nil) {
        storageKey = Self.key(for: directory)
        self.vault = vault ?? MusicSessionKeychain()
        do {
            var data = try self.vault.read(key: storageKey)
            let needsMigration = data == nil
            if data == nil { data = try self.vault.read(key: Self.legacyKey(for: directory)) }
            if data == nil, storageKey == "default-library.v1" {
                // App updates may move the iOS data container. Only this app's
                // legacy service is searched, and only for the normal library.
                // The newest snapshot is authoritative, even after sign-out.
                data = try self.vault.legacyEntries().max(by: { $0.modified < $1.modified })?.data
            }
            if let data {
                let saved = try JSONDecoder().decode(Saved.self, from: data)
                sessions = saved.sessions
                selectedID = sessions.contains(where: { $0.id == saved.selectedID }) ? saved.selectedID : sessions.first?.id
                if needsMigration { try self.vault.write(data, key: storageKey) }
            }
        } catch { self.error = "Your saved YouTube session could not be opened. It has been kept in Keychain. \(error.localizedDescription)" }
    }
    private func save(_ value: Saved) throws {
        try vault.write(JSONEncoder().encode(value), key: storageKey)
    }
    func select(_ id: String) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        do { try save(Saved(sessions: sessions, selectedID: id)); selectedID = id; error = nil }
        catch { self.error = error.localizedDescription }
    }
    func add(_ session: YouTubeMusicSession) throws {
        var next = sessions; next.removeAll { $0.id == session.id }; next.append(session)
        try save(Saved(sessions: next, selectedID: session.id))
        sessions = next; selectedID = session.id; error = nil
    }
    func remove(_ id: String) {
        let next = sessions.filter { $0.id != id }
        let selection = selectedID == id ? next.first?.id : selectedID
        do { try save(Saved(sessions: next, selectedID: selection)); sessions = next; selectedID = selection; error = nil }
        catch { self.error = error.localizedDescription }
    }
}

@MainActor final class YouTubeLoginController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published var ready = false
    @Published var busy = false
    @Published var error: String?
    @Published var location = "accounts.google.com"
    private let initial: YouTubeMusicSession?
    init(initial: YouTubeMusicSession? = nil) {
        self.initial = initial
        let configuration = WKWebViewConfiguration()
        #if os(macOS)
        // WKWebView's bare desktop UA omits Safari's product/version tokens.
        // Music treats that as an unsupported browser after Google's redirect.
        // Keep WebKit's real platform/engine UA and append the installed Safari
        // product information; the iPhone's working browser profile is unchanged.
        let safariVersion = Bundle(path: "/Applications/Safari.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "18.0"
        configuration.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        #endif
        // Each sign-in has its own cookie jar. Switching profiles seeds only the chosen account.
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self; webView.uiDelegate = self
    }
    func start() async {
        if let initial {
            for cookie in initial.cookies.compactMap(\.cookie) { await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) }
        }
        let address = initial == nil
            ? "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&prompt=select_account&continue=https%3A%2F%2Fmusic.youtube.com%2F"
            : "https://music.youtube.com/"
        webView.load(URLRequest(url: URL(string: address)!))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        location = webView.url?.host ?? "Google"
        ready = webView.url?.scheme == "https" && webView.url?.host == "music.youtube.com"
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = "Google could not load. \(error.localizedDescription)" }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
    func capture(into store: YouTubeSessionStore) async -> Bool {
        guard !busy, webView.url?.scheme == "https", webView.url?.host == "music.youtube.com" else { return false }
        busy = true; error = nil
        defer { busy = false }
        do {
            let probe = """
            (() => {
              if (!window.ytcfg || !window.ytcfg.get) return null;
              const get = k => window.ytcfg.get(k) == null ? null : String(window.ytcfg.get(k));
              const avatar = document.querySelector('ytmusic-nav-bar yt-avatar-shape img, ytmusic-nav-bar #avatar img');
              return { loggedIn: !!window.ytcfg.get('LOGGED_IN'), pageId:get('DELEGATED_SESSION_ID'), dataSyncId:get('DATASYNC_ID'),
                authUser:get('SESSION_INDEX'), visitorData:get('VISITOR_DATA'), clientVersion:get('INNERTUBE_CLIENT_VERSION'),
                name: avatar?.alt || 'YouTube Music account', avatar:avatar?.src || null };
            })()
            """
            guard let config = try await webView.evaluateJavaScript(probe) as? YTObject, config["loggedIn"] as? Bool == true else {
                error = "Finish signing in and choose your YouTube Music account or channel, then try again."; return false
            }
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            let allowed = cookies.filter { cookie in
                let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return domain == "youtube.com" || domain.hasSuffix(".youtube.com") || domain == "google.com" || domain.hasSuffix(".google.com")
            }.map(YouTubeCookie.init)
            let pageID = (config["pageId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let rawSync = config["dataSyncId"] as? String
            let syncID = pageID ?? rawSync?.components(separatedBy: "||").first
            let id = syncID ?? SHA256.hash(data: Data(allowed.map(\.value).joined().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            var session = YouTubeMusicSession(id: id, name: config["name"] as? String ?? "YouTube Music account", avatarURL: config["avatar"] as? String,
                cookies: allowed, authUser: config["authUser"] as? String ?? "0", pageID: pageID, dataSyncID: syncID,
                visitorData: config["visitorData"] as? String, clientVersion: config["clientVersion"] as? String)
            guard session.authorization(origin: "https://music.youtube.com") != nil else {
                error = "Google has not finished creating your YouTube session. Complete sign-in before continuing."; return false
            }
            let api = YouTubeMusicClient()
            await api.setSession(session)
            if let profile = try? await api.profile() { session.name = profile.name; session.avatarURL = profile.avatar ?? session.avatarURL }
            try store.add(session)
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
}

struct YouTubeLoginSheet: View {
    @ObservedObject var sessions: YouTubeSessionStore
    @StateObject private var controller: YouTubeLoginController
    @Environment(\.dismiss) private var dismiss
    init(sessions: YouTubeSessionStore, initial: YouTubeMusicSession? = nil) {
        self.sessions = sessions
        _controller = StateObject(wrappedValue: YouTubeLoginController(initial: initial))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Label(controller.location, systemImage: "lock.fill").font(.caption)
                Spacer()
                Button("Use this account") { Task { if await controller.capture(into: sessions) { dismiss() } } }
                    .buttonStyle(.borderedProminent).disabled(!controller.ready || controller.busy)
            }.padding()
            Text("Sign in, select your Personal or Brand channel in YouTube Music, then choose Use this account.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 10)
            if let error = controller.error { Text(error).font(.callout).foregroundStyle(.red).padding() }
            Divider()
            YouTubeWebView(webView: controller.webView)
        }
        .task { await controller.start() }
        #if os(macOS)
        .frame(width: 900, height: 740)
        #endif
    }
}

#if os(macOS)
struct YouTubeWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
struct YouTubeWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
