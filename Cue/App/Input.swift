import SwiftUI
import UIKit

/// The window, the last view-side responder a press reaches: a Back no view
/// took (focus on a view whose handlers are disabled, or on nothing — a page
/// or the player coming in, a panel opening) went on to the system and sent
/// the app to the tvOS home screen. Such a Back now does nothing (every
/// Back the app means is handled — the top bar's goes down to the page).
/// (The app delegate isn't in the chain: SwiftUI's adaptor puts its own.)
enum BackCatch {
    static func install() {
        hook(#selector(UIResponder.pressesBegan(_:with:)))
        hook(#selector(UIResponder.pressesEnded(_:with:)))
    }

    static func swallows(_ presses: NSSet) -> Bool {
        presses.contains { ($0 as? UIPress)?.type == .menu }
    }

    private typealias Press = @convention(c) (AnyObject, Selector, NSSet, UIPressesEvent?) -> Void

    /// UIWindow's method (its own, or the one it inherits) wrapped; the
    /// original runs under its own selector (UIResponder's passes the press
    /// on by it).
    private static func hook(_ selector: Selector) {
        guard let method = class_getInstanceMethod(UIWindow.self, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Press.self)
        let wrapped: @convention(block) (AnyObject, NSSet, UIPressesEvent?) -> Void = { window, presses, event in
            if swallows(presses) { return }
            original(window, selector, presses, event)
        }
        let imp = imp_implementationWithBlock(wrapped)
        if !class_addMethod(UIWindow.self, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }
}

/// The remote's last press (any button), and work waiting until it has
/// been still a while (`whenIdle`).
@MainActor
enum InputHold {
    /// The last press's start (any button).
    private(set) static var lastPress: CFTimeInterval = 0
    /// Its button, for the Log's DROP lines.
    private(set) static var lastPressName = ""
    /// The app's start, standing in for a press before the first.
    static let launched = CACurrentMediaTime()

    /// `body` once the remote has been still for `idle` seconds — for
    /// main-thread work that's out of sight but long enough to delay a
    /// press (taking down a page's views: ~0.3 s).
    static func whenIdle(for idle: Double = 1.5, _ body: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            var wait = idle
            while true {
                try? await Task.sleep(for: .seconds(wait))
                let still = CACurrentMediaTime() - lastPress
                if still >= idle { break }
                wait = idle - still
            }
            body()
        }
    }

    static func install() {
        hookSendEvent()
    }

    /// Play/Pause three times quickly, outside the player: a MARK in the log
    /// (the player has its shelf's flag: there Play/Pause pauses).
    private static var playPauses: [CFTimeInterval] = []
    private static func playPaused() {
        let now = CACurrentMediaTime()
        playPauses = playPauses.filter { now - $0 < 1 } + [now]
        guard playPauses.count >= 3, ProbeGate.isEnabled, !PlayerController.isPlaying else { return }
        playPauses = []
        CueLog.mark(from: "with Play/Pause")
        ToastCenter.shared.show("Marked in the log", icon: "flag")
    }

    private static func name(_ type: UIPress.PressType) -> String {
        switch type {
        case .upArrow: "Up"
        case .downArrow: "Down"
        case .leftArrow: "Left"
        case .rightArrow: "Right"
        case .select: "Select"
        case .menu: "Back"
        case .playPause: "Play/Pause"
        default: "press \(type.rawValue)"
        }
    }

    private typealias Send = @convention(c) (AnyObject, Selector, UIEvent) -> Void
    private static func hookSendEvent() {
        let selector = #selector(UIWindow.sendEvent(_:))
        guard let method = class_getInstanceMethod(UIWindow.self, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Send.self)
        let wrapped: @convention(block) (AnyObject, UIEvent) -> Void = { window, event in
            if let presses = (event as? UIPressesEvent)?.allPresses,
               presses.contains(where: { $0.phase == .began }) {
                MainActor.assumeIsolated {
                    lastPress = CACurrentMediaTime()
                    TrailerGate.shared.pressed()
                    if let press = presses.first(where: { $0.phase == .began }) { lastPressName = name(press.type) }
                    if presses.contains(where: { $0.type == .playPause && $0.phase == .began }) { playPaused() }
                }
            }
            original(window, selector, event)
        }
        method_setImplementation(method, imp_implementationWithBlock(wrapped))
    }
}

extension UIPress {
    /// The remote's button this press is: its own, or for a keyboard's key
    /// (the simulator, a Bluetooth keyboard) the one it stands for. A
    /// screen reading presses itself takes the key here and keeps it: passed
    /// on unhandled, UIKit makes it an arrow again only for whatever has
    /// focus, which behind a screen like that is the page under it.
    var remote: PressType {
        guard let key else { return type }
        switch key.keyCode {
        case .keyboardUpArrow: return .upArrow
        case .keyboardDownArrow: return .downArrow
        case .keyboardLeftArrow: return .leftArrow
        case .keyboardRightArrow: return .rightArrow
        case .keyboardReturnOrEnter, .keypadEnter: return .select
        case .keyboardEscape: return .menu
        case .keyboardSpacebar: return .playPause
        default: return type
        }
    }
}
