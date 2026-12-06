import Foundation
import Network
import UIKit

// MARK: - Shared Phone Companion HTTP & Web Shell

/// Minimal HTTP/1.1 request parser shared across Cue's local phone handoff
/// servers (`KeyHandoffServer`, `FormatterShareServer`, `AddonImportServer`).
struct PhoneHTTPRequest {
    let method: String
    let path: String
    let body: String
    let isComplete: Bool

    /// Browsers routinely probe `/favicon.ico` or touch icons alongside `GET /`;
    /// ignore these when deciding whether a person actually opened the page.
    var isAssetProbe: Bool {
        path == "/favicon.ico" || path.hasPrefix("/apple-touch-icon")
    }

    init?(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8),
              let headerEnd = text.range(of: "\r\n\r\n") ?? text.range(of: "\n\n"),
              let requestLine = text.split(whereSeparator: \.isNewline).first
        else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        method = parts.first.map { String($0).uppercased() } ?? "GET"
        let target = parts.dropFirst().first.map(String.init) ?? "/"
        path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        body = String(text[headerEnd.upperBound...])
        let declared = text.range(of: #"(?i)content-length:\s*(\d+)"#, options: .regularExpression)
            .flatMap { Int(text[$0].filter(\.isNumber)) } ?? 0
        isComplete = method != "POST" || body.utf8.count >= declared
    }
}

/// Shared networking helpers and Cue's unified monochrome iOS companion shell
/// served by the Apple TV over the LAN.
enum CuePhoneWeb {
    /// This device's IPv4 address on the LAN. Walks the interface list rather
    /// than assuming a name — the Apple TV is "en0" over Ethernet and Wi-Fi
    /// both, but not on every model, and picking wrong yields a dead QR.
    static func lanAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var best: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP == IFF_UP, flags & IFF_LOOPBACK == 0,
                  let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host,
                              socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            let ip = String(cString: host)
            if name.hasPrefix("en") { return ip }
            if best == nil { best = ip }
        }
        return best
    }

    /// Friendly display host (`.local` Bonjour name when available, else LAN IP)
    /// paired with the port, without scheme clutter for the TV subtitle.
    static func displayAddress(ip: String, port: UInt16) -> String {
        let rawHost = ProcessInfo.processInfo.hostName
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !rawHost.isEmpty, rawHost.lowercased().hasSuffix(".local") {
            return "\(rawHost):\(port)"
        }
        return "\(ip):\(port)"
    }

    @MainActor
    static var deviceName: String {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Apple TV" : name
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func formValue(_ name: String, in body: String) -> String {
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == name else { continue }
            return parts[1]
                .replacingOccurrences(of: "+", with: " ")
                .removingPercentEncoding ?? String(parts[1])
        }
        return ""
    }

    static func jsonString(_ key: String, in body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object[key] as? String
    }

    static func htmlResponse(_ html: String) -> Data {
        httpResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    static func jsonResponse(_ object: Any, status: String = "200 OK") -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
        return httpResponse(status: status, contentType: "application/json; charset=utf-8", body: body)
    }

    static func noContentResponse() -> Data {
        Data("HTTP/1.1 204 No Content\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
    }

    private static func httpResponse(status: String, contentType: String, body: Data) -> Data {
        let head = """
        HTTP/1.1 \(status)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Cache-Control: no-store\r
        Connection: close\r
        \r

        """
        return Data(head.utf8) + body
    }

    /// Unified modern iOS-native companion page shell with auto light/dark
    /// theme, Cue's high-contrast monochrome controls, live TV badge, and an
    /// HTTP-safe clipboard copy helper.
    @MainActor
    static func shell(
        title: String,
        subtitle: String,
        bodyHTML: String,
        script: String = "",
        footerNote: String = "Served locally from your Apple TV over your network."
    ) -> String {
        let tvName = escape(deviceName)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>\(escape(title)) · Cue</title>
        <style>
        :root{
          color-scheme:dark light;
          --bg:#0a0b0e;
          --card:#14161c;
          --well:#0d0f14;
          --border:rgba(255,255,255,.10);
          --border-strong:rgba(255,255,255,.22);
          --text:#f5f5f7;
          --muted:#9b9ea8;
          --subtle:#6c707d;
          --primary-bg:#f5f5f7;
          --primary-fg:#0a0b0e;
          --sec-bg:rgba(255,255,255,.08);
          --sec-fg:#f5f5f7;
          --ok:#34c759;
          --ok-bg:rgba(52,199,89,.14);
          --ok-border:rgba(52,199,89,.35);
          --err:#ff453a;
          --err-bg:rgba(255,69,58,.14);
          --err-border:rgba(255,69,58,.35);
          --shadow:0 10px 30px rgba(0,0,0,.35);
        }
        @media (prefers-color-scheme:light){
          :root{
            --bg:#f2f3f6;
            --card:#ffffff;
            --well:#f6f7fa;
            --border:rgba(0,0,0,.09);
            --border-strong:rgba(0,0,0,.22);
            --text:#111216;
            --muted:#5c606c;
            --subtle:#7b808e;
            --primary-bg:#111216;
            --primary-fg:#ffffff;
            --sec-bg:rgba(0,0,0,.06);
            --sec-fg:#111216;
            --ok:#1f9d45;
            --ok-bg:rgba(31,157,69,.10);
            --ok-border:rgba(31,157,69,.28);
            --err:#d92d20;
            --err-bg:rgba(217,45,32,.10);
            --err-border:rgba(217,45,32,.28);
            --shadow:0 8px 24px rgba(17,18,22,.06);
          }
        }
        *{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
        html,body{margin:0;padding:0;background:var(--bg);color:var(--text);
          font:16px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;
          -webkit-font-smoothing:antialiased}
        main{
          max-width:560px;margin:0 auto;
          padding:max(20px,env(safe-area-inset-top)) max(18px,env(safe-area-inset-right))
                  max(32px,env(safe-area-inset-bottom)) max(18px,env(safe-area-inset-left));
        }
        .topbar{
          display:flex;align-items:center;justify-content:space-between;gap:12px;
          margin-bottom:22px;
        }
        .brand{
          font-size:20px;font-weight:700;letter-spacing:-.02em;color:var(--text);
        }
        .pill{
          display:inline-flex;align-items:center;gap:7px;
          padding:6px 11px;border-radius:999px;
          background:var(--card);border:1px solid var(--border);
          font-size:12px;font-weight:600;color:var(--muted);
          max-width:68%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;
        }
        .dot{
          width:7px;height:7px;border-radius:50%;background:var(--ok);flex:0 0 7px;
          box-shadow:0 0 0 3px var(--ok-bg);
        }
        header{margin-bottom:18px}
        h1{margin:0 0 6px;font-size:26px;line-height:1.2;font-weight:700;letter-spacing:-.02em}
        .sub{margin:0;color:var(--muted);font-size:15px;line-height:1.48}
        .card{
          background:var(--card);border:1px solid var(--border);border-radius:18px;
          padding:16px;margin-bottom:14px;box-shadow:var(--shadow);
        }
        .label{
          font-size:12px;font-weight:600;text-transform:uppercase;letter-spacing:.06em;
          color:var(--muted);margin:0 0 10px;
        }
        input,textarea{
          width:100%;display:block;padding:13px 14px;font-size:16px;line-height:1.4;
          border-radius:12px;border:1px solid var(--border);background:var(--well);
          color:var(--text);font-family:ui-monospace,"SF Mono",Menlo,monospace;
          outline:none;transition:border-color .15s ease;
        }
        textarea{resize:vertical;min-height:92px}
        input:focus,textarea:focus{border-color:var(--border-strong)}
        input::placeholder,textarea::placeholder{color:var(--subtle)}
        pre{
          margin:0 0 12px;padding:12px 13px;background:var(--well);
          border-radius:12px;border:1px solid var(--border);
          font:13px/1.45 ui-monospace,"SF Mono",Menlo,monospace;
          white-space:pre-wrap;word-break:break-word;color:var(--text);
          -webkit-user-select:all;user-select:all;
        }
        .btn-primary,.btn-sec{
          width:100%;display:inline-flex;align-items:center;justify-content:center;gap:8px;
          padding:14px 16px;border-radius:13px;font-size:16px;font-weight:600;
          line-height:1.2;text-decoration:none;cursor:pointer;border:0;
          transition:opacity .15s ease,transform .12s ease,background-color .15s ease;
        }
        .btn-primary{margin-top:12px;background:var(--primary-bg);color:var(--primary-fg)}
        .btn-primary.busy,.btn-primary:disabled{opacity:.55;cursor:default}
        .btn-primary.copied{background:var(--ok);color:#fff}
        .btn-primary:active:not(:disabled),.btn-sec:active{transform:scale(.99)}
        .btn-sec{
          background:var(--sec-bg);color:var(--sec-fg);
          border:1px solid var(--border);margin-bottom:14px;
        }
        .banner{
          margin-top:12px;padding:11px 13px;border-radius:12px;
          font-size:14px;font-weight:500;line-height:1.4;display:none;
        }
        .banner.show{display:block}
        .banner.ok{background:var(--ok-bg);border:1px solid var(--ok-border);color:var(--ok)}
        .banner.err{background:var(--err-bg);border:1px solid var(--err-border);color:var(--err)}
        ol.steps{margin:0;padding-left:20px;color:var(--muted);font-size:14px;line-height:1.5}
        ol.steps li{margin:4px 0}
        ol.steps strong{color:var(--text);font-weight:600}
        details.card summary{
          cursor:pointer;list-style:none;font-size:13px;font-weight:600;
          color:var(--muted);display:flex;align-items:center;justify-content:space-between;
        }
        details.card summary::-webkit-details-marker{display:none}
        details.card summary::after{content:"Show";font-weight:500;color:var(--subtle)}
        details.card[open] summary::after{content:"Hide"}
        details.card[open] pre{margin-top:12px;margin-bottom:0}
        .addons{list-style:none;padding:0;margin:0}
        .addons li{
          display:flex;align-items:center;gap:12px;padding:10px 0;
          border-top:1px solid var(--border);
        }
        .addons li:first-child{border-top:0;padding-top:2px}
        .addons li:last-child{padding-bottom:2px}
        .addons img,.ph{
          width:40px;height:40px;border-radius:10px;flex:0 0 40px;
          object-fit:contain;background:var(--well);border:1px solid var(--border);
        }
        .ph{display:flex;align-items:center;justify-content:center;
          font-weight:700;font-size:15px;color:var(--muted)}
        .addon-meta{min-width:0;flex:1}
        .addon-meta strong{display:block;font-size:15px;font-weight:600;color:var(--text)}
        .addon-meta p{
          margin:2px 0 0;font-size:13px;color:var(--muted);
          display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;
        }
        .check{color:var(--ok);font-weight:700;font-size:16px;flex:0 0 auto}
        .done-box{text-align:center;padding:8px 4px}
        .done-mark{
          width:48px;height:48px;border-radius:50%;margin:0 auto 12px;
          background:var(--ok-bg);border:1px solid var(--ok-border);color:var(--ok);
          display:flex;align-items:center;justify-content:center;font-size:22px;font-weight:700;
        }
        .done-box h2{margin:0 0 6px;font-size:20px;font-weight:700}
        .done-box p{margin:0 0 14px;color:var(--muted);font-size:14px}
        .hidden{display:none!important}
        footer{margin-top:18px;font-size:12px;line-height:1.45;color:var(--subtle);text-align:center}
        </style>
        </head>
        <body>
        <main>
          <div class="topbar">
            <span class="brand">Cue</span>
            <span class="pill"><span class="dot"></span>Connected to \(tvName)</span>
          </div>
          <header>
            <h1>\(escape(title))</h1>
            <p class="sub">\(escape(subtitle))</p>
          </header>
          \(bodyHTML)
          <footer>\(escape(footerNote))</footer>
        </main>
        <script>
        window.cueCopy = function(text, btn, resetLabel) {
          function done() {
            btn.textContent = 'Copied ✓';
            btn.classList.add('copied');
            setTimeout(function() {
              btn.textContent = resetLabel;
              btn.classList.remove('copied');
            }, 1600);
          }
          function fallbackCopy() {
            var ta = document.createElement('textarea');
            ta.value = text;
            ta.setAttribute('readonly', '');
            ta.style.position = 'fixed';
            ta.style.top = '-9999px';
            document.body.appendChild(ta);
            ta.focus();
            ta.select();
            ta.setSelectionRange(0, ta.value.length);
            try { document.execCommand('copy'); } catch (e) {}
            document.body.removeChild(ta);
            done();
          }
          if (navigator.clipboard && window.isSecureContext) {
            navigator.clipboard.writeText(text).then(done).catch(fallbackCopy);
          } else {
            fallbackCopy();
          }
        };
        \(script)
        </script>
        </body>
        </html>
        """
    }
}

/// A one-field page this Apple TV serves on the local network so an API key can
/// be pasted from a phone instead of typed with the remote.
///
/// TMDB has no device/QR login: every v3 endpoint is authenticated by an API
/// key, and the flow that would hand one out needs a key to start. So the QR
/// can't come from TMDB — it points at this TV instead. Scan it, the phone
/// opens a form, the key arrives here, and the TV saves it. The phone is where
/// the key already is (it's on themoviedb.org in a browser tab), which is the
/// whole point.
///
/// Same shape and same limits as `AddonImportServer`, which does this for
/// manifest URLs:
///
/// * Bound to the LAN, and only while the screen showing the QR is open —
///   `stop()` on disappear. Not a background service.
/// * Bound endpoints only accept a string and hand it to `onSubmit`;
///   there is no shell, no filesystem, no proxying.
/// * http, not https. A self-signed cert on a LAN address trains people to
///   click through security warnings. That means the key crosses the local
///   network in the clear, which is why the page says so and why the screen
///   still offers on-TV entry for anyone who'd rather not.
@MainActor
final class KeyHandoffServer: ObservableObject {
    /// What the QR encodes, e.g. "http://192.168.1.20:8098". nil until the
    /// listener is actually up.
    @Published private(set) var address: String?
    /// Friendly display host+port (e.g. "Living-Room.local:8098").
    @Published private(set) var displayAddress: String?
    /// True once a phone browser requests the page in this session.
    @Published private(set) var phoneConnected = false
    @Published private(set) var lastError: String?
    /// Set once a submitted value was accepted, so the TV can say so.
    @Published private(set) var accepted = false

    /// What the page is asking for. Rendered on the phone.
    let title: String
    let blurb: String
    let placeholder: String
    let link: (title: String, url: String)?

    /// Validates and stores a submitted value. Returns the message to show on
    /// the phone, and whether it was accepted.
    var onSubmit: ((String) async -> (accepted: Bool, message: String))?

    init(title: String, blurb: String, placeholder: String, link: (title: String, url: String)? = nil) {
        self.title = title
        self.blurb = blurb
        self.placeholder = placeholder
        self.link = link
    }

    /// One below `AddonImportServer`'s port (`8099`), so screens never collide.
    private static let port: UInt16 = 8098

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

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

    /// Read until the headers are complete AND the declared body has arrived —
    /// a form POST routinely splits across packets.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let chunk { buffer.append(chunk) }
            Task { @MainActor in
                if error != nil { self.drop(connection); return }
                guard let request = PhoneHTTPRequest(buffer), request.isComplete else {
                    // Cap it: a connection that never completes its request
                    // would otherwise grow this buffer without bound.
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

        if request.method == "POST" && request.path == "/api/submit" {
            let raw = CuePhoneWeb.jsonString("value", in: request.body)
                ?? CuePhoneWeb.formValue("value", in: request.body)
            let result = await handleSubmit(raw)
            sendData(CuePhoneWeb.jsonResponse(["ok": result.ok, "message": result.message]), on: connection)
            return
        }

        var message: String?
        var ok = false
        if request.method == "POST" {
            let raw = CuePhoneWeb.formValue("value", in: request.body)
            let result = await handleSubmit(raw)
            ok = result.ok
            message = result.message
        }
        sendData(CuePhoneWeb.htmlResponse(Self.page(server: self, message: message, accepted: ok)),
                 on: connection)
    }

    private func handleSubmit(_ raw: String) async -> (ok: Bool, message: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return (false, "Paste your key first.") }
        guard let onSubmit else { return (false, "Ready when you are.") }
        let result = await onSubmit(value)
        if result.accepted { accepted = true }
        return (result.accepted, result.message)
    }

    private func sendData(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.drop(connection) }
        })
    }

    private static func page(server: KeyHandoffServer, message: String?, accepted: Bool) -> String {
        let linkHTML = server.link.flatMap { link -> String? in
            guard link.url.hasPrefix("https://") || link.url.hasPrefix("http://") else { return nil }
            return "<a class=\"btn-sec\" href=\"\(CuePhoneWeb.escape(link.url))\" target=\"_blank\" rel=\"noopener\">\(CuePhoneWeb.escape(link.title)) &#8599;</a>"
        } ?? ""

        let initialBanner: String = {
            guard let message, !message.isEmpty else { return "<div id=\"banner\" class=\"banner\"></div>" }
            let cls = accepted ? "ok" : "err"
            return "<div id=\"banner\" class=\"banner show \(cls)\">\(CuePhoneWeb.escape(message))</div>"
        }()

        let showDoneInitially = accepted || server.accepted
        let formHidden = showDoneInitially ? " hidden" : ""
        let doneHidden = showDoneInitially ? "" : " hidden"

        // The field is not `type=password`: the point of pasting from the phone
        // is being able to SEE that the right thing landed in the box.
        let bodyHTML = """
        \(linkHTML)
        <div id="form-card" class="card\(formHidden)">
          <form id="key-form" method="post" action="/">
            <label class="label" for="key-input">API Key</label>
            <input id="key-input" name="value" autocapitalize="off" autocorrect="off"
                   autocomplete="off" spellcheck="false"
                   placeholder="\(CuePhoneWeb.escape(server.placeholder))" autofocus>
            <button id="submit-btn" class="btn-primary" type="submit">Send to Apple TV</button>
          </form>
          \(initialBanner)
        </div>
        <div id="done-card" class="card done-box\(doneHidden)">
          <div class="done-mark">&#10003;</div>
          <h2>Saved to Apple TV</h2>
          <p id="done-msg">\(CuePhoneWeb.escape(message ?? "You can put your phone down — your Apple TV is ready."))</p>
          <button id="again-btn" class="btn-sec" type="button">Send a different key</button>
        </div>
        """

        let script = """
        (function() {
          var form = document.getElementById('key-form');
          var input = document.getElementById('key-input');
          var btn = document.getElementById('submit-btn');
          var banner = document.getElementById('banner');
          var formCard = document.getElementById('form-card');
          var doneCard = document.getElementById('done-card');
          var doneMsg = document.getElementById('done-msg');
          var againBtn = document.getElementById('again-btn');

          function showBanner(ok, text) {
            banner.textContent = text;
            banner.className = 'banner show ' + (ok ? 'ok' : 'err');
          }

          againBtn.addEventListener('click', function() {
            doneCard.classList.add('hidden');
            formCard.classList.remove('hidden');
            banner.className = 'banner';
            input.value = '';
            input.focus();
          });

          form.addEventListener('submit', function(e) {
            e.preventDefault();
            var value = input.value.trim();
            if (!value) {
              showBanner(false, 'Paste your key first.');
              input.focus();
              return;
            }
            btn.disabled = true;
            btn.classList.add('busy');
            btn.textContent = 'Checking\\u2026';
            banner.className = 'banner';

            fetch('/api/submit', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ value: value })
            })
            .then(function(r) { return r.json(); })
            .then(function(res) {
              btn.disabled = false;
              btn.classList.remove('busy');
              btn.textContent = 'Send to Apple TV';
              if (res && res.ok) {
                doneMsg.textContent = res.message || 'Saved — you can put your phone down.';
                formCard.classList.add('hidden');
                doneCard.classList.remove('hidden');
              } else {
                showBanner(false, (res && res.message) || 'Could not verify that key.');
              }
            })
            .catch(function() {
              btn.disabled = false;
              btn.classList.remove('busy');
              btn.textContent = 'Send to Apple TV';
              showBanner(false, 'Lost connection to your Apple TV. Make sure both devices are on the same network.');
            });
          });
        })();
        """

        return CuePhoneWeb.shell(
            title: server.title,
            subtitle: server.blurb,
            bodyHTML: bodyHTML,
            script: script,
            footerNote: "Served locally from your Apple TV over plain HTTP. Only use this on a network you trust."
        )
    }
}

/// Cue's official AIOStreams Custom Formatter templates, designed for Styled source
/// cards (and readable across any Stremio/Nuvio client).
enum AIOStreamsFormatter {
    static let nameTemplate =
        "{service.cached::istrue[\"⚡ \"||\"\"]}{service.cached::isfalse[\"⏳ \"||\"\"]}{stream.resolution::replace('2160p','4K')}{stream.quality::exists[\" · {stream.quality}\"||\"\"]}"

    static let descriptionTemplate = """
    {stream.size::>0["{stream.size::bytes}"||""]}{stream.bitrate::>0[" · {stream.bitrate::sbitrate}"||""]}
    {stream.visualTags::exists["{stream.visualTags::join(' · ')} "||""]}{stream.encode::exists["{stream.encode}"||""]}
    {stream.audioTags::exists["{stream.audioTags::join(' ')} "||""]}{stream.audioChannels::exists["{stream.audioChannels::join(' ')}"||""]}
    {stream.languages::exists["{stream.languages::join(', ')}"||""]}
    {addon.name}{service.shortName::exists[" · {service.shortName}"||""]}{stream.releaseGroup::exists[" · {stream.releaseGroup}"||""]}{stream.editions::exists[" · {stream.editions::join(' · ')}"||""]}
    """

    static let exampleOutput = """
    ⚡ 4K · Bluray Remux
    58.4 GB · 64 Mbps
    DV · HDR10+ HEVC
    TrueHD Atmos 7.1
    English, German
    Torrentio · RD · FraMeSToR · Extended
    """
}

/// Serves a read-only local page over the LAN so the user can scan a QR code on
/// their phone and copy Cue's AIOStreams Custom Formatter templates with one tap.
@MainActor
final class FormatterShareServer: ObservableObject {
    @Published private(set) var address: String?
    @Published private(set) var displayAddress: String?
    @Published private(set) var phoneConnected = false
    @Published private(set) var lastError: String?

    /// Installed AIOStreams configuration page, surfaced as an open-in-browser shortcut.
    var configureURL: String?

    /// Distinct from `KeyHandoffServer` (`8098`) and `AddonImportServer` (`8099`).
    private static let port: UInt16 = 8097
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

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

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func drop(_ connection: NWConnection) {
        connection.cancel()
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let chunk { buffer.append(chunk) }
            Task { @MainActor in
                if error != nil { self.drop(connection); return }
                guard let request = PhoneHTTPRequest(buffer), request.isComplete else {
                    if isComplete || buffer.count > 16 * 1024 { self.drop(connection) }
                    else { self.receive(connection, buffer: buffer) }
                    return
                }
                if request.isAssetProbe {
                    self.sendData(CuePhoneWeb.noContentResponse(), on: connection)
                } else {
                    self.phoneConnected = true
                    self.sendData(CuePhoneWeb.htmlResponse(Self.page(configureURL: self.configureURL)),
                                  on: connection)
                }
            }
        }
    }

    private func sendData(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.drop(connection) }
        })
    }

    private static func page(configureURL: String?) -> String {
        let nameEscaped = CuePhoneWeb.escape(AIOStreamsFormatter.nameTemplate)
        let descEscaped = CuePhoneWeb.escape(AIOStreamsFormatter.descriptionTemplate)
        let exampleEscaped = CuePhoneWeb.escape(AIOStreamsFormatter.exampleOutput)

        let configButton = configureURL.flatMap { url -> String? in
            guard url.hasPrefix("https://") || url.hasPrefix("http://") else { return nil }
            return "<a class=\"btn-sec\" href=\"\(CuePhoneWeb.escape(url))\" target=\"_blank\" rel=\"noopener\">Open AIOStreams Config &#8599;</a>"
        } ?? ""

        let bodyHTML = """
        \(configButton)
        <div class="card">
          <div class="label">Name Template</div>
          <pre id="name-tpl">\(nameEscaped)</pre>
          <button class="btn-primary" type="button"
                  onclick="cueCopy(document.getElementById('name-tpl').textContent, this, 'Copy Name Template')">Copy Name Template</button>
        </div>
        <div class="card">
          <div class="label">Description Template</div>
          <pre id="desc-tpl">\(descEscaped)</pre>
          <button class="btn-primary" type="button"
                  onclick="cueCopy(document.getElementById('desc-tpl').textContent, this, 'Copy Description Template')">Copy Description Template</button>
        </div>
        <div class="card">
          <div class="label">How to apply</div>
          <ol class="steps">
            <li>Open your <strong>AIOStreams</strong> settings.</li>
            <li>Go to <strong>Formatter</strong> and select <strong>Custom</strong>.</li>
            <li>Paste the Name and Description templates above, then save.</li>
          </ol>
        </div>
        <details class="card">
          <summary>Example Output</summary>
          <pre>\(exampleEscaped)</pre>
        </details>
        """

        return CuePhoneWeb.shell(
            title: "Cue Formatter for AIOStreams",
            subtitle: "Copy both templates into AIOStreams → Formatter → Custom.",
            bodyHTML: bodyHTML
        )
    }
}
