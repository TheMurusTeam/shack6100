import UIKit
import ShackCore
import X6100Kit

/// Popover: a frequency to type (kHz) and the quick bands (amateur, CB,
/// broadcast), as the Mac's band menu and direct frequency field. A band
/// goes back to where the radio last was in it (BandMemory). Closes after
/// tuning.
///
/// XIB: BandViewController.xib (File's Owner: BandViewController)
///   - frequencyField: UITextField (kHz) → action tuneTyped:
///   - bandsStack:     UIStackView, vertical: the band buttons are added in code
@MainActor
final class BandViewController: UIViewController {
    @IBOutlet private var frequencyField: UITextField!
    @IBOutlet private var bandsStack: UIStackView!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// Bands per row of buttons.
    /// Bands per row: 6 on the iPad, 4 on the iPhone (Pocket), whose
    /// narrower sheet would truncate the titles.
    private static var perRow: Int { UIDevice.current.userInterfaceIdiom == .phone ? 4 : 6 }

    /// Shows it as a popover from `source`, sized to its content.
    static func present(from source: UIView, in host: UIViewController) {
        host.presentPopover(BandViewController(nibName: "BandViewController", bundle: nil), from: source)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        frequencyField.text = radio.frequency.map(Self.kHzText)
        addSection("Amateur", QuickBand.amateur) { $0.name.replacingOccurrences(of: "HAM ", with: "") }
        addSection("CB", QuickBand.cb) { $0.name == "FREEBAND" ? "Freeband" : $0.name }
        // "BCAST 22m" → "22m", "BCAST MW" → "MW": the section names them.
        addSection("Broadcast", QuickBand.broadcast) { $0.name.replacingOccurrences(of: "BCAST ", with: "") }
        fitPreferredContentSize()
    }

    private func addSection(_ title: String, _ bands: [QuickBand], name: (QuickBand) -> String) {
        guard !bands.isEmpty else { return }
        let header = UILabel()
        header.text = title.uppercased()
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        header.textColor = .secondaryLabel
        bandsStack.addArrangedSubview(header)
        let current = radio.frequency
        for start in stride(from: 0, to: bands.count, by: Self.perRow) {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            for band in bands[start..<min(start + Self.perRow, bands.count)] {
                let on = current.map(band.contains) == true
                var c: UIButton.Configuration = on ? .filled() : .gray()
                c.title = name(band)
                c.titleLineBreakMode = .byTruncatingTail
                let button = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                    self?.go(to: band)
                })
                button.widthAnchor.constraint(equalToConstant: 86).isActive = true
                row.addArrangedSubview(button)
            }
            bandsStack.addArrangedSubview(row)
        }
    }

    /// Tune: the typed frequency, in kHz (comma or point).
    @IBAction func tuneTyped(_ sender: Any) {
        let text = (frequencyField.text ?? "").replacingOccurrences(of: ",", with: ".")
        guard let kHz = Double(text), kHz > 0 else {
            frequencyField.becomeFirstResponder()
            return
        }
        tune(Int((kHz * 1000).rounded()))
    }

    /// A band button: back to the frequency and mode the radio last had in
    /// that band (its start the first time); the current ones are kept for
    /// their band (BandMemory, as the Mac's band menu).
    private func go(to band: QuickBand) {
        BandMemory.go(to: band, radio: radio)
        dismiss(animated: true)
    }

    private func tune(_ hz: Int) {
        model.tune(exactly: hz)
        dismiss(animated: true)
    }

    static func kHzText(_ hz: Int) -> String {
        hz % 1000 == 0 ? "\(hz / 1000)" : String(format: "%.3f", Double(hz) / 1000)
    }
}
