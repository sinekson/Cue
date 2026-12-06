import SwiftUI

/// Live state displayed on Cue's 2-column TV QR handoff stage.
enum PhoneHandoffStatus: Equatable {
    case starting
    case waiting
    case connected
    case done(String)
    case error(String)
}

/// Flat tvOS action button matching Cue's monochrome focus look (`FlatControl`).
struct PhoneHandoffButton: View {
    private static let focusScale: CGFloat = 1.06

    let title: String
    var icon: String? = nil
    var disabled = false
    let action: () -> Void

    init(_ title: String, icon: String? = nil, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Face(title: title, icon: icon, disabled: disabled)
        }
        .buttonStyle(SettingsPress(lift: Self.focusScale))
        .disabled(disabled)
    }

    private struct Face: View {
        @Environment(\.isFocused) private var focused
        let title: String
        let icon: String?
        let disabled: Bool

        var body: some View {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 23, weight: .semibold))
            }
            .foregroundStyle(focused ? FlatControl.contentOnFocus : CueInk.primary)
            .padding(.horizontal, 32)
            .frame(height: 62)
            .background {
                Capsule(style: .continuous)
                    .fill(focused ? FlatControl.focus : FlatControl.rest)
                    .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 16, y: 8)
            }
            .opacity(disabled ? 0.45 : 1)
            .scaleEffect(focused ? PhoneHandoffButton.focusScale : 1)
            .animation(FlatControl.focusChange, value: focused)
        }
    }
}

/// Unified 2-column Apple TV stage for local phone QR handoff flows:
/// elevated QR platter + quiet Bonjour/IP address on the left; live connection
/// pill, title, instructions, custom body, and flat actions on the right.
struct PhoneHandoffStage<BodyContent: View, Actions: View>: View {
    let title: String
    let subtitle: String
    let qrAddress: String?
    let displayAddress: String?
    let status: PhoneHandoffStatus
    let error: String?
    var completed = false
    var completedLabel = "Saved"
    @ViewBuilder let bodyContent: () -> BodyContent
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ZStack {
            ATVBackground()
            HStack(alignment: .center, spacing: 80) {
                leftPlatter
                    .frame(width: 380)

                VStack(alignment: .leading, spacing: 22) {
                    statusPill
                    Text(title)
                        .font(.system(size: 46, weight: .bold))
                        .foregroundStyle(CueInk.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.system(size: 24))
                        .foregroundStyle(CueInk.secondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                    bodyContent()
                    HStack(spacing: 20) {
                        actions()
                    }
                    .padding(.top, 12)
                }
                .frame(maxWidth: 700, alignment: .leading)
            }
            .padding(.horizontal, 120)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var leftPlatter: some View {
        if completed {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(FlatControl.restSubtle)
                .frame(width: 352, height: 352)
                .overlay {
                    VStack(spacing: 18) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 96))
                            .foregroundStyle(CueColor.success)
                        Text(completedLabel)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(CueInk.primary)
                    }
                    .padding(CueSpacing.lg)
                }
        } else if let qrAddress {
            VStack(spacing: 18) {
                QRCodeView(string: qrAddress, side: 312)
                    .shadow(color: .black.opacity(0.28), radius: 28, y: 14)
                Text(displayAddress ?? qrAddress)
                    .font(.system(size: 18, weight: .medium, design: .monospaced))
                    .foregroundStyle(CueInk.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        } else if let error {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(FlatControl.restSubtle)
                .frame(width: 352, height: 352)
                .overlay {
                    VStack(spacing: 16) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 64))
                            .foregroundStyle(CueColor.error)
                        Text(error)
                            .font(.system(size: 20))
                            .foregroundStyle(CueInk.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(CueSpacing.lg)
                }
        } else {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(FlatControl.restSubtle)
                .frame(width: 352, height: 352)
                .overlay {
                    CueLoadingView(label: "Starting")
                }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 10) {
            switch status {
            case .starting:
                Circle()
                    .fill(CueInk.tertiary)
                    .frame(width: 8, height: 8)
                Text("Starting local server…")
                    .foregroundStyle(CueInk.secondary)
            case .waiting:
                Circle()
                    .fill(CueInk.secondary)
                    .frame(width: 8, height: 8)
                Text("Scan with your phone")
                    .foregroundStyle(CueInk.secondary)
            case .connected:
                Circle()
                    .fill(CueColor.success)
                    .frame(width: 9, height: 9)
                Text("Phone connected")
                    .foregroundStyle(CueInk.primary)
            case .done(let text):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(CueColor.success)
                Text(text)
                    .foregroundStyle(CueInk.primary)
            case .error(let text):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(CueColor.error)
                Text(text)
                    .foregroundStyle(CueColor.error)
            }
        }
        .font(.system(size: 19, weight: .semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Capsule().fill(FlatControl.restSubtle))
    }
}

extension PhoneHandoffStage where BodyContent == EmptyView {
    init(
        title: String,
        subtitle: String,
        qrAddress: String?,
        displayAddress: String?,
        status: PhoneHandoffStatus,
        error: String?,
        completed: Bool = false,
        completedLabel: String = "Saved",
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            qrAddress: qrAddress,
            displayAddress: displayAddress,
            status: status,
            error: error,
            completed: completed,
            completedLabel: completedLabel,
            bodyContent: { EmptyView() },
            actions: actions
        )
    }
}

/// Settings → Home & Content → Add from your phone: a QR pointing at a small
/// page this Apple TV serves on the local network, so manifest URLs can be
/// pasted from a phone instead of typed on the remote.
///
/// Configuring an add-on (`configuring`): the same page, for that add-on —
/// a button to its settings page, and a field for the new link its settings
/// may give, which replaces exactly that add-on.
///
/// The server runs ONLY while this screen is up (see `onAppear`/`onDisappear`)
/// — it is a tool the viewer opened, not a service left listening.
struct AddonPhoneAddView: View {
    @ObservedObject var addonManager: AddonManager
    @StateObject private var server = AddonImportServer()
    var configuring: InstalledAddon? = nil
    let onDone: () -> Void

    private var status: PhoneHandoffStatus {
        if server.lastError != nil { return .error("Network unavailable") }
        if !server.accepted.isEmpty {
            return .done(server.accepted.count == 1
                         ? "Added \(server.accepted[0].name)"
                         : "Added \(server.accepted.count) add-ons")
        }
        if server.phoneConnected { return .connected }
        if server.address != nil { return .waiting }
        return .starting
    }

    var body: some View {
        PhoneHandoffStage(
            title: configuring.map { "Configure \($0.displayName)" } ?? "Add from your phone",
            subtitle: configuring == nil
                ? "Scan with your phone camera or open the address on the same Wi-Fi network, then paste one or more manifest links."
                : "Scan with your phone to open this add-on's settings, then paste any updated link back to replace it in Cue.",
            qrAddress: server.address,
            displayAddress: server.displayAddress,
            status: status,
            error: server.lastError
        ) {
            if !server.accepted.isEmpty {
                // Echo what the phone sent so it is obvious it worked
                // without walking back to the TV to check the list.
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(server.accepted.prefix(3)) { addon in
                        HStack(spacing: 14) {
                            RemoteImage(url: addon.logo, contentMode: .fit, maxDimension: 42)
                                .frame(width: 42, height: 42)
                                .background(FlatControl.rest,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text(addon.name)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(CueInk.primary)
                                .lineLimit(1)
                            Spacer(minLength: 12)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(CueColor.success)
                        }
                    }
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(FlatControl.restSubtle))
            }
        } actions: {
            PhoneHandoffButton("Done", icon: "checkmark", action: onDone)
        }
        .onAppear {
            if let configuring {
                server.pageTitle = "Configure \(configuring.displayName)"
                server.pagePrompt = "Change its settings, then — if they give you a new link — paste it here. It replaces this add-on in Cue, keeping its place and name."
                server.pageButton = "Use this link"
                server.pageLink = configuring.configureURL.map { ("Open \(configuring.displayName)'s settings", $0) }
                server.singleURL = true
            }
            var currentTarget = configuring
            server.onInstall = { url in
                do {
                    if let target = currentTarget {
                        try await addonManager.replace(target, withManifestURL: url)
                    } else {
                        try await addonManager.install(manifestURL: url)
                    }
                    // Report what actually installed — the manifest's own name,
                    // logo and description — rather than echoing the link back.
                    // A URL tells you nothing about what you just added.
                    let normalized = AddonManager.normalizeManifestURL(url)
                    guard let installed = addonManager.addons.first(where: { $0.manifestURL == normalized })
                    else {
                        return .success(.init(manifestURL: url, name: url,
                                              logo: nil, description: nil))
                    }
                    if currentTarget != nil { currentTarget = installed }
                    return .success(.init(manifestURL: url,
                                          name: installed.displayName,
                                          logo: installed.manifest.logo,
                                          description: installed.manifest.description))
                } catch {
                    return .failure(error)
                }
            }
            server.start()
        }
        .onDisappear { server.stop() }
        .onExitCommand(perform: onDone)
    }
}
