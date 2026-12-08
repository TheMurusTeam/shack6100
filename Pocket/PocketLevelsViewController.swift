import UIKit

/// The iPhone's Levels sheet: the iPad's Levels panel (RF gain, squelch,
/// power, zoom) and, under it, the AINR amount and AGC from the iPad's
/// DSP panel (DSPViewController with PocketDSPExtras.xib). The iPhone has
/// no DSP sheet: its five DSP buttons are always on the main screen.
@MainActor
final class PocketLevelsViewController: UIViewController {
    private let levels = LevelsViewController(nibName: "LevelsViewController", bundle: nil)
    private let extras = DSPViewController(nibName: "PocketDSPExtras", bundle: nil)

    static func present(from source: UIView, in host: UIViewController) {
        host.presentPopover(PocketLevelsViewController(), from: source)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let column = UIStackView()
        column.axis = .vertical
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            column.topAnchor.constraint(equalTo: view.topAnchor),
            column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        for child in [levels, extras] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            column.addArrangedSubview(child.view)
            child.didMove(toParent: self)
        }
    }
}
