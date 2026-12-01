import Foundation

// ─────────────────────────────────────────────────────────────────────────────
//  TEMPLATE — copy this file to `Cue/Secrets.swift` and fill in your keys.
//
//      cp Secrets.example.swift Cue/Secrets.swift
//
//  `Cue/Secrets.swift` is gitignored, so your keys never enter the repo. This
//  template lives at the repo root so it is NOT compiled into the app.
//
//  The values point the app at the Nuvio account backend (QR sign-in and
//  sync). TMDB and MDBList keys are not here: each viewer enters their own in
//  the app.
// ─────────────────────────────────────────────────────────────────────────────

enum Secrets {
    // Nuvio account backend (Supabase). Leave blank to disable the account.
    static let supabaseURL = ""
    static let supabaseFallbackURL = ""
    static let supabaseAnonKey = ""
    static let tvLoginWebBaseURL = "https://nuvio.tv/tv-login"
    static let avatarPublicBaseURL = ""
}
