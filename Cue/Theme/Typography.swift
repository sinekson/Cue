import SwiftUI

/// Type roles of the older screens (onboarding, sign-in, the add-on and key
/// pages, toasts). The rest set their own sizes on the base
/// (CLAUDE.md, Design rules: Text). Sizes at the 1920×1080 reference.
enum CueFont {
    static let heroTitle = Font.system(size: 62, weight: .bold)
    static let pageTitle = Font.system(size: 46, weight: .bold)
    static let body = Font.system(size: 23, weight: .regular)
    static let button = Font.system(size: 23, weight: .semibold)
}
