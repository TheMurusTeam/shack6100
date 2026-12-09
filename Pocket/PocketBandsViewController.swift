import UIKit
import ShackCore

/// BANDS on the iPhone: the iPad's info tabs (PhoneContextViewController,
/// with PocketBands.xib), one under the other in a page that scrolls: the
/// DX Cluster options, the activity per band, the band conditions, the MUF
/// and foF2 maps and the space weather. No radio part; the radio stays as
/// in PHONE (the panel sets PHONE's mode and filter when coming from
/// another app).
@MainActor
final class PocketBandsViewController: UIViewController {
    private let panel = PhoneContextViewController(nibName: "PocketBands", bundle: nil)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.indicatorStyle = .white
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        addChild(panel)
        let content = panel.view!
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        panel.didMove(toParent: self)
    }
}
