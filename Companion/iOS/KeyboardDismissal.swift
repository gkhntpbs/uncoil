import SwiftUI
import UIKit

/// Installs one tap recognizer on the window that ends editing when a tap
/// lands anywhere outside a text field.
///
/// `cancelsTouchesInView = false`, so the tap still reaches whatever was under
/// it — a button, a list row, a picker — and the recognizer ignores touches that
/// start inside a text input, so tapping a field (or moving the caret) never
/// closes its own keyboard. Installed once from the app root; it attaches to the
/// window the root view lives in.
struct KeyboardDismissInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView { InstallerView() }
    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isHidden = true
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            KeyboardDismissRecognizer.install(on: window)
        }
    }
}

final class KeyboardDismissRecognizer: NSObject, UIGestureRecognizerDelegate {
    private static let shared = KeyboardDismissRecognizer()
    private static let name = "uncoil.keyboard-dismiss"

    static func install(on window: UIWindow) {
        guard !(window.gestureRecognizers ?? []).contains(where: { $0.name == name }) else { return }
        let tap = UITapGestureRecognizer(target: shared, action: #selector(dismiss(_:)))
        tap.name = name
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = shared
        window.addGestureRecognizer(tap)
    }

    @objc private func dismiss(_ recognizer: UITapGestureRecognizer) {
        recognizer.view?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITextField || current is UITextView { return false }
            view = current.superview
        }
        return true
    }

    /// Never competes with the controls' own recognizers.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}

/// Ends editing from code — what the keyboard toolbar's Done button calls.
enum Keyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
