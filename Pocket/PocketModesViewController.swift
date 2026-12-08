import UIKit
import ShackCore

/// The sheet of the apps (PHONE, FT8…), from the app button of the main
/// screen: one large button each, the current one filled; the apps the
/// iPhone does not have yet greyed. A tap chooses and closes.
@MainActor
final class PocketModesViewController: UIViewController {
    private let current: RadioApp
    private let onSelect: (RadioApp) -> Void

    static func present(from source: UIView, in host: UIViewController, current: RadioApp,
                        onSelect: @escaping (RadioApp) -> Void) {
        host.presentPopover(PocketModesViewController(current: current, onSelect: onSelect), from: source)
    }

    init(current: RadioApp, onSelect: @escaping (RadioApp) -> Void) {
        self.current = current
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            view.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: 20),
            column.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            view.bottomAnchor.constraint(equalTo: column.bottomAnchor, constant: 20),
        ])
        for app in PocketMainViewController.listedApps {
            let available = PocketMainViewController.availableApps.contains(app)
            var c: UIButton.Configuration = app == current ? .filled() : .gray()
            if app == current { c.baseBackgroundColor = .systemPurple }
            c.cornerStyle = .large
            c.attributedTitle = AttributedString(app.title, attributes: AttributeContainer([
                .font: UIFont.systemFont(ofSize: 20, weight: .semibold),
            ]))
            if !available { c.subtitle = "Coming soon" }
            c.titleAlignment = .center
            let button = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                let choose = self.onSelect
                self.dismiss(animated: true) { if app != self.current { choose(app) } }
            })
            button.isEnabled = available
            button.heightAnchor.constraint(equalToConstant: 56).isActive = true
            column.addArrangedSubview(button)
        }
    }
}
