import SwiftUI

struct YouTubeConnectionView: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: YouTubeAccount
    @ViewState private var showsSetup = false
    @ViewState private var showsAbout = false

    init(account: YouTubeAccount, showsSetup: Bool = false) {
        self.account = account
        _showsSetup = ViewState(wrappedValue: showsSetup)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("YouTube Music").font(.title2.bold())
                    Spacer()
                    SymbolButton(symbol: "xmark", label: "Close YouTube Music") { dismiss() }.disabled(account.busy)
                }
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "play.circle.fill").font(.system(size: 45)).foregroundStyle(Color.bitChord)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(account.connected ? "Your playlists, in reach." : "Bring your playlists along.").font(.title3.bold())
                        Text(account.connected ? "Google account connected · Read-only access" : "Connect your Google account to see playlists you own on YouTube.")
                            .font(.subheadline).foregroundStyle(Color.quiet)
                    }
                }
                Text("Songs and playlists play in the YouTube Music app or website. BitChord’s player is for your local audio.")
                    .font(.footnote).foregroundStyle(Color.quiet)

                if let error = account.error {
                    Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Color.bitChord)
                        .accessibilityIdentifier("youtube-connection-error")
                }
                if let status = account.status {
                    Text(status).font(.footnote).foregroundStyle(Color.quiet).accessibilityIdentifier("youtube-connection-status")
                }

                if account.connected { playlistSection }
                else {
                    if !account.configured {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("One-time Google setup", systemImage: "gearshape").font(.headline)
                            Text("This personal build needs a Google app ID before account sign-in is available. You can browse songs without it.")
                                .font(.subheadline).foregroundStyle(Color.quiet)
                            Button(showsSetup ? "Hide setup steps" : "Set up Google connection") { showsSetup.toggle() }
                                .buttonStyle(.bordered).accessibilityIdentifier("youtube-setup")
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white, in: RoundedRectangle(cornerRadius: 13))
                    }
                    if showsSetup { setupSection }
                    if account.configured || showsSetup {
                        Button { Task { await account.connect() } } label: {
                            Label("Continue with Google", systemImage: "person.crop.circle")
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }.buttonStyle(.borderedProminent).disabled(!account.configured || account.busy)
                            .accessibilityIdentifier("youtube-sign-in")
                        if account.configured && !showsSetup {
                            Button("Change Google setup") { showsSetup = true }.font(.footnote).disabled(account.busy)
                        }
                    }
                }

                if account.busy {
                    HStack {
                        ProgressView(account.signingIn ? "Waiting for Google…" : "Updating connection…")
                        Spacer()
                        if account.signingIn { Button("Cancel") { account.cancelSignIn() } }
                    }.font(.footnote)
                }
                Divider()
                Button {
                    store.searchYouTube = true
                    store.selectTab(.search)
                    dismiss()
                } label: {
                    Label("Browse without an account", systemImage: "magnifyingglass").frame(maxWidth: .infinity).padding(.vertical, 5)
                }.buttonStyle(.bordered).disabled(account.busy).accessibilityIdentifier("youtube-browse")
                YouTubeOpenButton(url: URL(string: "https://music.youtube.com")!, title: "Open YouTube Music")
                    .font(.subheadline)
                Link("Manage Google access", destination: URL(string: "https://myaccount.google.com/connections")!).font(.footnote)
                Text("BitChord asks only to read your YouTube account. It cannot edit playlists. Your password stays with Google; sign-in tokens are kept in this device’s Keychain.")
                    .font(.caption).foregroundStyle(Color.quiet)
                Button("About BitChord") { showsAbout = true }.font(.footnote)
            }.padding(24)
        }
        .background(Color.paper).foregroundStyle(Color.ink).tint(Color.bitChord).preferredColorScheme(.light)
        .interactiveDismissDisabled(account.busy)
        .task { await account.restore() }
        .sheet(isPresented: $showsAbout) { MusicSettingsView().environmentObject(store) }
        #if os(macOS)
        .frame(width: 520, height: 740)
        #endif
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Set up once, then sign in").font(.headline)
            Text("1. Create a Google Cloud project and enable YouTube Data API v3.")
            Link("Open Google API setup", destination: URL(string: "https://console.cloud.google.com/apis/library/youtube.googleapis.com")!)
            Text("2. In Google Auth Platform, configure the app’s audience and add your Google email as a test user. Add the YouTube read-only permission under Data Access.")
            Text("3. Create an OAuth client with application type iOS (also for this Mac build). Use this app’s bundle ID:")
            Text(Bundle.main.bundleIdentifier ?? "com.jobin.cadence").font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.white, in: RoundedRectangle(cornerRadius: 8))
            Link("Open Google Auth Platform", destination: URL(string: "https://console.cloud.google.com/auth/clients")!)
            Text("4. Copy its Client ID below, then choose Continue with Google. Use your YouTube Music account and allow read-only access.")
            TextField("Google OAuth Client ID", text: $account.clientID, axis: .vertical)
                .textFieldStyle(.plain).font(.system(.footnote, design: .monospaced))
                .autocorrectionDisabled().padding(12).background(.white, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
                .disabled(account.busy).accessibilityIdentifier("youtube-client-id")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                #endif
            Text("Use the Client ID ending in .apps.googleusercontent.com, not an API key or password. Google may ask you to sign in again while your project is in testing.")
                .font(.caption).foregroundStyle(Color.quiet)
        }.font(.subheadline)
    }

    private var playlistSection: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Your YouTube playlists").font(.headline)
                Spacer()
                Button { Task { await account.refresh() } } label: { Image(systemName: "arrow.clockwise").frame(width: 36, height: 36) }
                    .buttonStyle(.bordered).disabled(account.busy).accessibilityLabel("Refresh YouTube playlists")
            }
            Text("Shows playlists you own. Music mixes and playlists saved from other people may not appear here.")
                .font(.footnote).foregroundStyle(Color.quiet)
            if account.loaded && account.playlists.isEmpty {
                Text("No owned playlists were returned for this account. You can still find your music in YouTube Music.")
                    .font(.subheadline).foregroundStyle(Color.quiet).padding(.vertical, 8)
            }
            ForEach(account.playlists) { playlist in
                YouTubeOpenButton(url: playlist.url, title: playlist.snippet.title,
                                  subtitle: "\(playlist.contentDetails.itemCount) items · Opens in YouTube Music")
                    .padding(13).background(.white, in: RoundedRectangle(cornerRadius: 10))
            }
            if account.nextPage != nil {
                Button("Load more playlists") { Task { await account.refresh(more: true) } }.disabled(account.busy)
            }
            Button("Disconnect Google account", role: .destructive) { Task { await account.disconnect() } }
                .font(.footnote).disabled(account.busy)
        }
    }
}

struct YouTubeOpenButton: View {
    @EnvironmentObject private var store: MusicStore
    @Environment(\.openURL) private var openURL
    @ViewState private var openFailed = false
    let url: URL
    let title: String
    var subtitle: String? = nil
    var body: some View {
        Button {
            openURL(url) { accepted in
                if accepted { store.pause() }
                else { openFailed = true }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.circle").foregroundStyle(Color.bitChord)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.subheadline.weight(.medium))
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Color.quiet) }
                }
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Color.bitChord)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(title), open in YouTube Music")
            .alert("YouTube Music could not open", isPresented: $openFailed) {
                Button("OK", role: .cancel) { }
            } message: { Text("Check that a browser is available and try again.") }
    }
}

struct YouTubeConnectionCard: View {
    @EnvironmentObject private var store: MusicStore
    var body: some View {
        Button { store.showsYouTube = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "play.circle.fill").font(.system(size: 32)).foregroundStyle(Color.bitChord)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Connect YouTube Music").font(.system(size: 15, weight: .semibold))
                    Text("Browse songs or connect your Google playlists.").font(.system(size: 12)).foregroundStyle(Color.quiet)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.bitChord)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0xF2EBE7), in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("connect-youtube-music")
    }
}
