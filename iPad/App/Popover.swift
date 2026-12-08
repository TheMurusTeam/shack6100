import UIKit

extension UIViewController {
    /// Shows `controller` as a popover pointing at `source`, sized by its
    /// own `preferredContentSize`; it closes with a tap outside.
    /// On the iPhone (Pocket) a sheet from the bottom instead, as tall as
    /// the content (`preferredContentSize`), or half the screen when the
    /// controller gives no size; it can be dragged up to full height.
    func presentPopover(_ controller: UIViewController, from source: UIView) {
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Lists in a navigation controller (Channels) give their own
            // height; measuring them would find only the header.
            if !(controller is UINavigationController) { fitToPhoneWidth(controller) }
            controller.modalPresentationStyle = .pageSheet
            if let sheet = controller.sheetPresentationController {
                let fit = UISheetPresentationController.Detent.custom(identifier: .init("content")) { [weak controller] context in
                    guard let h = controller?.preferredContentSize.height, h > 0 else { return nil }
                    return min(h, context.maximumDetentValue)
                }
                sheet.detents = [fit, .medium(), .large()]
                sheet.prefersGrabberVisible = true
                sheet.selectedDetentIdentifier = .init("content")
            }
            present(controller, animated: true)
            return
        }
        controller.modalPresentationStyle = .popover
        if let p = controller.popoverPresentationController {
            p.sourceView = source
            p.sourceRect = source.bounds
            p.permittedArrowDirections = [.up, .down]
        }
        present(controller, animated: true)
    }

    /// iPhone: the panels are the iPad's, whose XIBs (and code) give some
    /// views fixed widths wider than the phone (the filter shape 640, the
    /// sliders 280–440, the band buttons 86…). Those widths become
    /// preferences (low priority), so the content shrinks to the screen's
    /// width: sliders and the shape get shorter, labels and buttons keep
    /// their natural size. Then the height for that width, for the sheet.
    private func fitToPhoneWidth(_ controller: UIViewController) {
        controller.loadViewIfNeeded()
        let width = view.window?.bounds.width ?? view.bounds.width
        guard width > 0, let root = controller.view else { return }
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            stack.append(contentsOf: v.subviews)
            // Fixed widths only: from the XIB or the code, not UIKit's own
            // (those have an identifier, or are content-size constraints).
            for c in v.constraints where type(of: c) == NSLayoutConstraint.self && c.identifier == nil
                && c.firstItem === v && c.firstAttribute == .width && c.secondItem == nil
                && c.relation == .equal && c.priority == .required {
                c.isActive = false
                c.priority = .defaultLow
                c.isActive = true
            }
        }
        root.bounds.size.width = width
        root.setNeedsLayout()
        root.layoutIfNeeded()
        let size = root.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        controller.preferredContentSize = CGSize(width: width, height: ceil(size.height))
    }

    /// The size of a popover's content from its Auto Layout constraints.
    func fitPreferredContentSize() {
        view.layoutIfNeeded()
        preferredContentSize = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
}
