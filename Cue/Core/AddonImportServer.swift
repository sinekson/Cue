import Foundation
import Network

/// A tiny HTTP server on the Apple TV so add-ons can be added from a phone.
///
/// Typing a manifest URL on a TV remote is miserable, and the existing
/// "Add-on Setup" QR only goes the other way (it *exports* what is installed).
/// This serves a one-field page on the local network; the QR on screen is just
/// its address, so scanning it opens the form with no app to install.
///
/// Deliberately small and deliberately local:
///
/// * Bound to the LAN interface only, and only while the screen showing the QR
///   is open — `stop()` on disappear. It is not a background service.
/// * No shell, no filesystem, no proxying. The only thing it accepts is a
///   manifest URL, which goes through the same `AddonManager.install` path as
///   a URL typed on the TV, so the same validation applies.
/// * http, not https: a self-signed certificate on a LAN address would make
///   every phone show a security warning, which trains exactly the wrong
///   instinct. Nothing secret crosses it.
@MainActor
final class AddonImportServer: ObservableObject {
    /// What the QR encodes, e.g. "http://192.168.1.20:8099". nil until the
    /// listener is actually up.
    @Published private(set) var address: String?
    /// Friendly display host+port (e.g. "Living-Room.local:8099").
    @Published private(set) var displayAddress: String?
    /// True once a phone browser requests the page in this session.
    @Published private(set) var phoneConnected = false
    /// What an install actually turned out to be. A manifest URL says nothing
    /// about what you just added — the point of echoing this back is to show
    /// the add-on, not the link that fetched it.
    struct AddedAddon: Identifiable, Equatable {
        var id: String { manifestURL }
        let manifestURL: String
        let name: String
        let logo: String?
        let description: String?
    }

    /// Add-ons accepted so far this session, newest first — echoed to both the
    /// phone and the TV so you can see the phone worked.
    @Published private(set) var accepted: [AddedAddon] = []
    @Published private(set) var lastError: String?

    /// Installs an accepted URL. Set by the view so this type stays free of
    /// any dependency on AddonManager.
    var onInstall: ((String) async -> Result<AddedAddon, Error>)?

    /// Page copy, with the add-on flow's wording as the default. The server
    /// is deliberately generic — anything pasted goes through `onInstall` —
    /// so other paste-from-phone flows can reuse it by swapping these before
    /// `start()`.
    var pageTitle = "Add add-ons"
    var pagePrompt = "Paste an add-on's manifest URL — or several, one per line. A new link for an add-on you already have replaces it."
    var pagePlaceholder = "https://…/manifest.json"
    var pageButton = "Add to Cue"
    var pageEmptyMessage = "Enter a manifest URL."
    /// A button above the field (configuring: the add-on's settings page).
    var pageLink: (title: String, url: String)?
    /// Keep only the first newline-separated URL (e.g. when reconfiguring a single add-on).
    var singleURL = false

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// Fixed rather than ephemeral so the QR is stable across restarts of the
    /// screen; high enough to need no privilege.
    private static let port: UInt16 = 8099

    func start() {
        guard listener == nil else { return }
        lastError = nil
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let port = NWEndpoint.Port(rawValue: Self.port) else { return }
            let listener = try NWListener(using: params, on: port)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        if let ip = CuePhoneWeb.lanAddress() {
                            self?.address = "http://\(ip):\(Self.port)"
                            self?.displayAddress = CuePhoneWeb.displayAddress(ip: ip, port: Self.port)
                        } else {
                            self?.address = nil
                            self?.displayAddress = nil
                            self?.lastError = "This Apple TV isn't on a network."
                        }
                    case .failed(let error):
                        self?.lastError = error.localizedDescription
                        self?.stop()
                    default: break
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        address = nil
        displayAddress = nil
        phoneConnected = false
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func drop(_ connection: NWConnection) {
        connection.cancel()
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    /// Read until the headers are complete AND the declared body has arrived.
    /// A form POST routinely splits across packets, so parsing the first chunk
    /// alone would silently lose submissions.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let chunk { buffer.append(chunk) }
            Task { @MainActor in
                if error != nil { self.drop(connection); return }
                guard let request = PhoneHTTPRequest(buffer), request.isComplete else {
                    // Cap it: without this a connection that never sends a
                    // complete request grows this buffer without bound.
                    if isComplete || buffer.count > 64 * 1024 { self.drop(connection) }
                    else { self.receive(connection, buffer: buffer) }
                    return
                }
                await self.respond(to: request, on: connection)
            }
        }
    }

    private func respond(to request: PhoneHTTPRequest, on connection: NWConnection) async {
        if request.isAssetProbe {
            sendData(CuePhoneWeb.noContentResponse(), on: connection)
            return
        }

        phoneConnected = true

        if request.method == "POST" && request.path == "/api/install" {
            let raw = CuePhoneWeb.jsonString("url", in: request.body)
                ?? CuePhoneWeb.formValue("url", in: request.body)
            let result = await handleInstall(raw)
            let serialized = accepted.map { addon -> [String: String] in
                [
                    "name": addon.name,
                    "description": addon.description ?? "",
                    "logo": addon.logo ?? "",
                ]
            }
            sendData(CuePhoneWeb.jsonResponse([
                "ok": result.ok,
                "message": result.message,
                "accepted": serialized,
            ]), on: connection)
            return
        }

        var message: String?
        var messageOK = true
        if request.method == "POST" {
            let raw = CuePhoneWeb.formValue("url", in: request.body)
            let result = await handleInstall(raw)
            messageOK = result.ok
            message = result.message
        }
        sendData(CuePhoneWeb.htmlResponse(page(accepted: accepted, message: message, messageOK: messageOK)),
                 on: connection)
    }

    private func handleInstall(_ raw: String) async -> (ok: Bool, message: String) {
        let parsed = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let urls = singleURL ? Array(parsed.prefix(1)) : parsed
        guard !urls.isEmpty else { return (false, pageEmptyMessage) }

        var results: [String] = []
        var successes = 0
        var failures = 0
        for url in urls {
            guard let onInstall else { break }
            switch await onInstall(url) {
            case .success(let addon):
                // Newest first, and never twice: re-adding an installed
                // add-on succeeds, and a duplicate row would suggest two.
                accepted.removeAll { $0.manifestURL == addon.manifestURL }
                accepted.insert(addon, at: 0)
                results.append("Added \(addon.name)")
                successes += 1
            case .failure(let error):
                results.append("Couldn't add: \(error.localizedDescription)")
                failures += 1
            }
        }
        let allOK = successes > 0 && failures == 0
        let summary = results.isEmpty ? pageEmptyMessage : results.joined(separator: " · ")
        return (allOK, summary)
    }

    private func sendData(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.drop(connection) }
        })
    }

    private func page(accepted: [AddedAddon], message: String?, messageOK: Bool) -> String {
        Self.page(accepted: accepted, message: message, messageOK: messageOK,
                  title: pageTitle, prompt: pagePrompt,
                  placeholder: pagePlaceholder, button: pageButton,
                  singleURL: singleURL, link: pageLink)
    }

    private static func page(accepted: [AddedAddon], message: String?, messageOK: Bool,
                             title: String, prompt: String,
                             placeholder: String, button: String,
                             singleURL: Bool,
                             link: (title: String, url: String)?) -> String {
        // Logos load straight from the add-on's own host — the phone has
        // internet, and proxying them through the TV would mean this server
        // fetching arbitrary URLs on request, which it deliberately does not.
        let rows = accepted.map { addon -> String in
            let initial = String(addon.name.prefix(1)).uppercased()
            let art = addon.logo.flatMap { logo -> String? in
                guard logo.hasPrefix("https://") || logo.hasPrefix("http://") else { return nil }
                return "<img src=\"\(CuePhoneWeb.escape(logo))\" alt=\"\" loading=\"lazy\">"
            } ?? "<span class=\"ph\">\(CuePhoneWeb.escape(initial.isEmpty ? "A" : initial))</span>"
            let blurb = addon.description.map { "<p>\(CuePhoneWeb.escape($0))</p>" } ?? ""
            return "<li>\(art)<div class=\"addon-meta\"><strong>\(CuePhoneWeb.escape(addon.name))</strong>\(blurb)</div><span class=\"check\">&#10003;</span></li>"
        }

        let listHidden = accepted.isEmpty ? " hidden" : ""
        let listHTML = """
        <div id="added-card" class="card\(listHidden)">
          <div class="label">Added to Apple TV</div>
          <ul id="added-list" class="addons">\(rows.joined())</ul>
        </div>
        """

        let initialBanner: String = {
            guard let message, !message.isEmpty else { return "<div id=\"banner\" class=\"banner\"></div>" }
            let cls = messageOK ? "ok" : "err"
            return "<div id=\"banner\" class=\"banner show \(cls)\">\(CuePhoneWeb.escape(message))</div>"
        }()

        // Only an http(s) link: it comes from a third-party manifest URL.
        let linkHTML = link.flatMap { link -> String? in
            guard link.url.hasPrefix("https://") || link.url.hasPrefix("http://") else { return nil }
            return "<a class=\"btn-sec\" href=\"\(CuePhoneWeb.escape(link.url))\" target=\"_blank\" rel=\"noopener\">\(CuePhoneWeb.escape(link.title)) &#8599;</a>"
        } ?? ""

        let rowsCount = singleURL ? 3 : 5
        let buttonLabelJS = CuePhoneWeb.escape(button)

        let bodyHTML = """
        \(linkHTML)
        <div class="card">
          <form id="install-form" method="post" action="/">
            <label class="label" for="url-input">Manifest URL</label>
            <textarea id="url-input" name="url" rows="\(rowsCount)" autocapitalize="off"
                      autocorrect="off" autocomplete="off" spellcheck="false"
                      placeholder="\(CuePhoneWeb.escape(placeholder))" autofocus></textarea>
            <button id="install-btn" class="btn-primary" type="submit">\(CuePhoneWeb.escape(button))</button>
          </form>
          \(initialBanner)
        </div>
        \(listHTML)
        """

        let script = """
        (function() {
          var form = document.getElementById('install-form');
          var input = document.getElementById('url-input');
          var btn = document.getElementById('install-btn');
          var banner = document.getElementById('banner');
          var addedCard = document.getElementById('added-card');
          var addedList = document.getElementById('added-list');
          var idleLabel = btn.textContent || '\(buttonLabelJS)';

          function showBanner(ok, text) {
            banner.textContent = text;
            banner.className = 'banner show ' + (ok ? 'ok' : 'err');
          }

          function renderAddons(items) {
            if (!items || !items.length) return;
            addedList.textContent = '';
            items.forEach(function(item) {
              var li = document.createElement('li');
              var logo = item.logo || '';
              if (logo.indexOf('https://') === 0 || logo.indexOf('http://') === 0) {
                var img = document.createElement('img');
                img.src = logo;
                img.alt = '';
                img.loading = 'lazy';
                li.appendChild(img);
              } else {
                var ph = document.createElement('span');
                ph.className = 'ph';
                ph.textContent = (item.name || 'A').slice(0, 1).toUpperCase();
                li.appendChild(ph);
              }
              var meta = document.createElement('div');
              meta.className = 'addon-meta';
              var strong = document.createElement('strong');
              strong.textContent = item.name || '';
              meta.appendChild(strong);
              if (item.description) {
                var p = document.createElement('p');
                p.textContent = item.description;
                meta.appendChild(p);
              }
              li.appendChild(meta);
              var check = document.createElement('span');
              check.className = 'check';
              check.textContent = '\\u2713';
              li.appendChild(check);
              addedList.appendChild(li);
            });
            addedCard.classList.remove('hidden');
          }

          form.addEventListener('submit', function(e) {
            e.preventDefault();
            var value = input.value.trim();
            if (!value) {
              showBanner(false, 'Enter a manifest URL first.');
              input.focus();
              return;
            }
            btn.disabled = true;
            btn.classList.add('busy');
            btn.textContent = 'Installing\\u2026';
            banner.className = 'banner';

            fetch('/api/install', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ url: value })
            })
            .then(function(r) { return r.json(); })
            .then(function(res) {
              btn.disabled = false;
              btn.classList.remove('busy');
              btn.textContent = idleLabel;
              if (res) {
                renderAddons(res.accepted);
                showBanner(!!res.ok, res.message || '');
                if (res.ok) input.value = '';
              }
            })
            .catch(function() {
              btn.disabled = false;
              btn.classList.remove('busy');
              btn.textContent = idleLabel;
              showBanner(false, 'Lost connection to your Apple TV. Make sure both devices are on the same network.');
            });
          });
        })();
        """

        return CuePhoneWeb.shell(
            title: title,
            subtitle: prompt,
            bodyHTML: bodyHTML,
            script: script
        )
    }
}
