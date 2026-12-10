import UIKit
import ShackCore

/// The sheet of the apps (PHONE, FT8…), from the app button of the main
/// screen: one large button each, the current one filled; the apps the
/// iPhone does not have yet greyed; under them, apart, BANDS (no radio
/// app: the propagation and DX Cluster panels). A tap chooses and closes.
@MainActor
final class PocketModesViewController: UIViewController {
    private let current: RadioApp
    private let showsBands: Bool
    private let onSelect: (RadioApp) -> Void
    private let onBands: () -> Void

    /// `showsBands`: BANDS is shown now (`current` is then not ticked).
    static func present(from source: UIView, in host: UIViewController, current: RadioApp, showsBands: Bool,
                        onSelect: @escaping (RadioApp) -> Void, onBands: @escaping () -> Void) {
        host.presentPopover(PocketModesViewController(current: current, showsBands: showsBands,
                                                      onSelect: onSelect, onBands: onBands), from: source)
    }

    init(current: RadioApp, showsBands: Bool, onSelect: @escaping (RadioApp) -> Void, onBands: @escaping () -> Void) {
        self.current = current
        self.showsBands = showsBands
        self.onSelect = onSelect
        self.onBands = onBands
        super.init(nibName: nil, bundle: nil)
    }

    /// One large button, filled (purple) when it is the screen shown.
    private static func configuration(_ title: String, on: Bool) -> UIButton.Configuration {
        var c: UIButton.Configuration = on ? .filled() : .gray()
        if on { c.baseBackgroundColor = .systemPurple }
        c.cornerStyle = .large
        c.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 20, weight: .semibold),
        ]))
        c.titleAlignment = .center
        return c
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
        ])
        // The bottom only for measuring the sheet's height (low priority):
        // in a taller sheet the buttons keep their height, the space stays
        // under them (it stretched the last button, FT8).
        let bottom = view.bottomAnchor.constraint(equalTo: column.bottomAnchor, constant: 20)
        bottom.priority = .defaultLow
        bottom.isActive = true
        for app in PocketMainViewController.listedApps {
            let available = PocketMainViewController.availableApps.contains(app)
            let on = app == current && !showsBands
            var c = Self.configuration(app.title, on: on)
            if !available { c.subtitle = "Coming soon" }
            let button = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                let choose = self.onSelect
                self.dismiss(animated: true) { if !on { choose(app) } }
            })
            button.isEnabled = available
            button.heightAnchor.constraint(equalToConstant: 56).isActive = true
            column.addArrangedSubview(button)
        }
        // BANDS, apart from the radio apps.
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(28, after: last) }
        let bandsOn = showsBands
        let bands = UIButton(configuration: Self.configuration("BANDS", on: bandsOn), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let choose = self.onBands
            self.dismiss(animated: true) { if !bandsOn { choose() } }
        })
        bands.heightAnchor.constraint(equalToConstant: 56).isActive = true
        column.addArrangedSubview(bands)
    }
}
