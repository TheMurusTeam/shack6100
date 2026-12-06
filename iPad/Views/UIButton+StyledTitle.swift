import UIKit

extension UIButton {
    /// Changes only the title. A button with a configuration (filled,
    /// from the XIB) keeps the XIB's font and colours: setting
    /// `configuration.title` would drop the XIB's title font, and the title
    /// would go back to the system's size.
    func setStyledTitle(_ title: String) {
        guard var c = configuration else {
            setTitle(title, for: .normal)
            return
        }
        if let attributes = c.attributedTitle?.runs.first?.attributes {
            c.attributedTitle = AttributedString(title, attributes: attributes)
        } else {
            c.title = title
        }
        configuration = c
    }
}
