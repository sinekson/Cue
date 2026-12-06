import SwiftUI

// MARK: - Services (Settings → Accounts → TMDB, MDBList)

/// A service's key: what it's for, where to get one, how to check and store it.
enum ServiceKey {
    case tmdb, mdblist

    var name: String { self == .tmdb ? "TMDB" : "MDBList" }

    /// Where a key comes from.
    var howTo: String {
        switch self {
        case .tmdb: return "Keys are free: sign in at themoviedb.org, open Settings → API and copy the API Key (v3 auth)."
        case .mdblist: return "Keys are free at mdblist.com/preferences."
        }
    }

    /// The phone page's server (`KeyHandoffServer`), saving what's sent once
    /// it's checked — as typing it on the TV; a typo says so on the phone,
    /// where it can be fixed.
    @MainActor
    func handoffServer() -> KeyHandoffServer {
        KeyHandoffServer(
            title: "\(name) API key",
            blurb: phoneBlurb,
            placeholder: "Paste your \(name) API key",
            link: phoneLink
        )
    }

    @MainActor
    func serve(_ server: KeyHandoffServer, save: @escaping (String) -> Void) {
        server.onSubmit = { value in
            guard await validate(value) else {
                return (false, "That key didn't work. Check you copied all of it.")
            }
            save(value)
            return (true, "Saved — you can put your phone down.")
        }
        server.start()
    }

    /// The phone page's plain-text subtitle.
    var phoneBlurb: String {
        switch self {
        case .tmdb:
            return "Copy your API Key (v3 auth) from TMDB settings and paste it below."
        case .mdblist:
            return "Copy your API key from MDBList preferences and paste it below."
        }
    }

    /// Shortcut button rendered on the phone companion page.
    var phoneLink: (title: String, url: String) {
        switch self {
        case .tmdb:
            return ("Open TMDB API Settings", "https://www.themoviedb.org/settings/api")
        case .mdblist:
            return ("Open MDBList Preferences", "https://mdblist.com/preferences")
        }
    }

    func validate(_ key: String) async -> Bool {
        await check(key) == true
    }

    /// Whether the service takes the key; nil when it couldn't be reached.
    func check(_ key: String) async -> Bool? {
        switch self {
        case .tmdb: return await TMDBService.check(apiKey: key)
        case .mdblist: return await MDBListService.check(apiKey: key)
        }
    }
}

extension MDBListUsage.Snapshot {
    /// "312 of 1,000".
    var requestsToday: String { "\((limit - remaining).formatted()) of \(limit.formatted())" }
}

extension ServiceKey {
    /// The key's last four, the rest dots: enough to tell keys apart, not
    /// enough to copy off a photo of the screen.
    static func masked(_ key: String) -> String {
        String(repeating: "•", count: 10) + key.suffix(4)
    }
}

/// Scan-to-enter for a key: this Apple TV serves a one-field page on the
/// local network and shows its address as a QR. Neither service has a
/// device login, so the hand-off happens between the phone and the TV.
struct KeyHandoffPage: View {
    let service: ServiceKey
    let save: (String) -> Void
    let onDone: () -> Void

    @StateObject private var server: KeyHandoffServer

    init(service: ServiceKey, save: @escaping (String) -> Void, onDone: @escaping () -> Void) {
        self.service = service
        self.save = save
        self.onDone = onDone
        _server = StateObject(wrappedValue: service.handoffServer())
    }

    private var status: PhoneHandoffStatus {
        if server.lastError != nil { return .error("Network unavailable") }
        if server.accepted { return .done("Key saved") }
        if server.phoneConnected { return .connected }
        if server.address != nil { return .waiting }
        return .starting
    }

    var body: some View {
        PhoneHandoffStage(
            title: "Send your \(service.name) key",
            subtitle: "Scan with your phone camera or open the address on the same Wi-Fi network, then paste your \(service.name) API key.",
            qrAddress: server.address,
            displayAddress: server.displayAddress,
            status: status,
            error: server.lastError,
            completed: server.accepted,
            completedLabel: "Key Saved"
        ) {
            PhoneHandoffButton(
                server.accepted ? "Done" : "Cancel",
                icon: server.accepted ? "checkmark" : nil,
                action: onDone
            )
        }
        .onAppear { service.serve(server, save: save) }
        .onDisappear { server.stop() }
        .onExitCommand(perform: onDone)
    }
}

/// A small curated ISO-639-1 language list for TMDB's language.
enum TMDBLanguages {
    static let options = ["en", "es", "fr", "de", "it", "pt", "ja", "ko", "zh", "hi", "ru", "ar"]

    static func displayName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }
}
