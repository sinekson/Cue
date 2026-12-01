import SwiftUI

/// A deep-link add-on install (`stremio://…`, `…/manifest.json`, `cue://`)
/// waiting for the viewer's yes. Anything that can make tvOS open a URL —
/// another app, a QR code, AirPlay — could otherwise add a stream provider:
/// the manifest is read first (a plain read), the add-on is named in the
/// prompt, and nothing is installed until Install. Both outcomes are toasted.
@MainActor
final class AddonInstallPrompt: ObservableObject {
    struct Pending: Identifiable {
        let id = UUID()
        let manifestURL: String
        let name: String
        /// Already installed: "Update" instead of "Install".
        let isUpdate: Bool
    }

    @Published var pending: Pending?
    /// Reading a manifest for the prompt: a second link doesn't queue a
    /// second prompt.
    private var reading = false

    /// Reads the manifest so the prompt can name the add-on, then asks.
    func request(_ manifestURL: String, addons: AddonManager) {
        guard !reading, pending == nil else { return }
        reading = true
        Task { @MainActor in
            defer { reading = false }
            let normalized = AddonManager.normalizeManifestURL(manifestURL)
            guard let manifest = try? await StremioAPI.manifest(url: normalized) else {
                ToastCenter.shared.show("Couldn't read that add-on's manifest", icon: "exclamationmark.triangle")
                return
            }
            pending = Pending(manifestURL: normalized,
                              name: manifest.name.isEmpty ? normalized : manifest.name,
                              isUpdate: addons.addons.contains { $0.manifestURL == normalized })
        }
    }

    /// Install or Update pressed.
    func confirm(_ pending: Pending, addons: AddonManager) {
        self.pending = nil
        Task { @MainActor in
            do {
                try await addons.install(manifestURL: pending.manifestURL)
                ToastCenter.shared.show(pending.isUpdate ? "Updated \(pending.name)" : "Installed \(pending.name)",
                                        icon: "checkmark.circle")
            } catch {
                ToastCenter.shared.show("Couldn't install \(pending.name)", icon: "exclamationmark.triangle")
            }
        }
    }
}

extension View {
    /// The prompt as a tvOS alert: focusable, and Back is Cancel (a refusal,
    /// the safe answer to a prompt the viewer may not have asked for).
    func addonInstallPrompt(_ prompt: AddonInstallPrompt, addons: AddonManager) -> some View {
        alert(prompt.pending?.isUpdate == true ? "Update add-on?" : "Install add-on?",
              isPresented: Binding(get: { prompt.pending != nil }, set: { if !$0 { prompt.pending = nil } }),
              presenting: prompt.pending) { pending in
            Button(pending.isUpdate ? "Update" : "Install") { prompt.confirm(pending, addons: addons) }
            Button("Cancel", role: .cancel) { prompt.pending = nil }
        } message: { pending in
            Text("\(pending.name)\n\(pending.manifestURL)\n\nThis add-on will be able to supply stream links and subtitles to Cue.")
        }
    }
}
