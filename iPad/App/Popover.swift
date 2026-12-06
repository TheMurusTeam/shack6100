import UIKit

extension UIViewController {
    /// Shows `controller` as a popover pointing at `source`, sized by its
    /// own `preferredContentSize`; it closes with a tap outside.
    func presentPopover(_ controller: UIViewController, from source: UIView) {
        controller.modalPresentationStyle = .popover
        if let p = controller.popoverPresentationController {
            p.sourceView = source
            p.sourceRect = source.bounds
            p.permittedArrowDirections = [.up, .down]
        }
        present(controller, animated: true)
    }

    /// The size of a popover's content from its Auto Layout constraints.
    func fitPreferredContentSize() {
        view.layoutIfNeeded()
        preferredContentSize = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
}
