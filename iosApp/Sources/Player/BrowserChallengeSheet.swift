import UIKit
import WebKit

@MainActor
final class BrowserChallengeSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
    private var onClose: (() -> Void)?

    static func present(host: String, webView: WKWebView, onClose: @escaping () -> Void) -> () -> Void {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
        guard var presenter = scene?.keyWindow?.rootViewController else {
            onClose()
            return {}
        }
        while let presented = presenter.presentedViewController { presenter = presented }

        let sheet = BrowserChallengeSheet()
        sheet.onClose = onClose
        sheet.modalPresentationStyle = .pageSheet
        sheet.view.backgroundColor = .systemBackground

        let message = UILabel()
        message.text = "Checking \(host)… This site checks that a person is browsing. This closes by itself; tick the box if one appears."
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [message, webView])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        message.setContentCompressionResistancePriority(.required, for: .vertical)
        sheet.view.addSubview(stack)
        let safe = sheet.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        sheet.presentationController?.delegate = sheet
        presenter.present(sheet, animated: true)
        return { [weak sheet] in sheet?.dismiss(animated: true) }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onClose?()
        onClose = nil
    }
}
