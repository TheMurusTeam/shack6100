import UIKit

extension UIButton.Configuration {
    /// The footer's buttons, the same in every app (2026-12-04, PHONE's TX
    /// as the model, FT8's font): filled, grey (`color` when on, red for
    /// TX), white bold 19 pt title, large corners; 48 high (the XIBs).
    /// The footers' other buttons (WEFAX, NAVTEX, DSC) have the same style
    /// in their XIBs (gen_ipad_xibs.py, footer_button).
    static func footer(_ title: String, color: UIColor? = nil) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.title = title
        c.baseBackgroundColor = color ?? .systemGray
        c.baseForegroundColor = .white
        c.cornerStyle = .large
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = .systemFont(ofSize: 19, weight: .bold)
            return a
        }
        return c
    }
}
