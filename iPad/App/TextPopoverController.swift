import UIKit

/// A small popover with a few lines of text: the iPad's tooltip (band plan
/// details on a long press). Built in code, a single label.
final class TextPopoverController: UIViewController {
    private let text: String

    init(text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 14)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: 16),
            view.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: 14),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
        fitPreferredContentSize()
    }
}
