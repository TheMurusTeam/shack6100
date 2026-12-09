import UIKit
import ShackCore
import X6100Kit

/// App area of WEFAX (receive only): the views of ShackCore's WEFAXSession.
/// Left: the scope (over `scopeGuide`), the controls, the schedule of the
/// station the radio is tuned to. Right, from the radio panel down: the
/// fax (double tap: Normal / Full zoom), with the messages over it and,
/// once a saved fax has been cleaned (Denoise Post Proc.), Original /
/// Processed.
///
/// Faxes: Documents/WEFAX (visible in the Files app), as on the radio.
///
/// XIB: WEFAXContextViewController.xib (File's Owner: WEFAXContextViewController)
///   - scopeGuide: the view the scope is laid over (top left)
///   - denoiseButton, zoomButton: UIButton (menus filled in code)
///   - alignLabel, tiltLabel: UILabel; alignStepper → alignChanged:,
///     tiltStepper → tiltChanged: (UIStepper, ranges set in code)
///   - autoSlantSwitch → autoSlantChanged: (UISwitch)
///   - scheduleFrame, faxFrame: views the schedule and the fax are built in
/// In the footer, WEFAXFooter.xib (File's Owner: this class too, read
/// before this view by MainViewController's PanelFooterViewController):
///   - stationButton: UIButton (menu filled in code)
///   - autoButton → autoRX:, manualButton → manualRX:, clearButton → clearFax:
/// On the iPhone (Pocket, PocketWEFAXPanel.xib) the fax and the schedule
/// share one place, one at a time, and the buttons have short titles:
///   - pageControl: UISegmentedControl → pageChanged: (Fax, Schedule;
///     segments set in code)
/// All outlets are optional.
@MainActor
final class WEFAXContextViewController: UIViewController, AppPanel {
    @IBOutlet var scopeGuide: UIView?
    @IBOutlet private var stationButton: UIButton?
    @IBOutlet private var autoButton: UIButton?
    @IBOutlet private var manualButton: UIButton?
    @IBOutlet private var clearButton: UIButton?
    @IBOutlet private var alignLabel: UILabel?
    @IBOutlet private var alignStepper: UIStepper?
    @IBOutlet private var tiltLabel: UILabel?
    @IBOutlet private var tiltStepper: UIStepper?
    @IBOutlet private var autoSlantSwitch: UISwitch?
    @IBOutlet private var denoiseButton: UIButton?
    @IBOutlet private var zoomButton: UIButton?
    @IBOutlet private var scheduleFrame: UIView?
    @IBOutlet private var faxFrame: UIView?
    @IBOutlet private var pageControl: UISegmentedControl?

    let wefax = WEFAXSession()
    private let faxView = FaxView()
    private let schedule = WEFAXScheduleView()
    private let statusLabel = PaddedLabel()
    private let ppControl = UISegmentedControl(items: ["Original", "Processed"])
    private var closed = false

    var scopePanel: UIViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scopeGuide?.backgroundColor = .clear
        if let f = faxFrame { buildFax(in: f) }
        if let f = scheduleFrame {
            f.backgroundColor = .clear
            schedule.frame = f.bounds
            schedule.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            f.addSubview(schedule)
        }
        alignStepper?.minimumValue = Double(WEFAXSession.alignRange.lowerBound)
        alignStepper?.maximumValue = Double(WEFAXSession.alignRange.upperBound)
        alignStepper?.stepValue = Double(WEFAXSession.alignStep)
        tiltStepper?.minimumValue = Double(WEFAXSession.tiltRange.lowerBound)
        tiltStepper?.maximumValue = Double(WEFAXSession.tiltRange.upperBound)
        tiltStepper?.stepValue = Double(WEFAXSession.tiltStep)
        for s in [alignStepper, tiltStepper] { s?.autorepeat = true }

        wefax.onFax = { [weak self] in self?.updateFax() }
        wefax.onMessage = { [weak self] m, s in self?.show(m, for: s) }
        wefax.onMode = { [weak self] in self?.updateButtons() }
        wefax.onAlignTilt = { [weak self] in self?.updateAlignTilt() }
        wefax.onStation = { [weak self] in self?.schedule.station = self?.wefax.currentStation }
        wefax.onFrequency = { [weak self] in self?.updateStationButton() }
        wefax.onProcessed = { [weak self] in self?.updateFax() }

        if let c = pageControl {
            c.removeAllSegments()
            for (i, t) in ["Fax", "Schedule"].enumerated() { c.insertSegment(withTitle: t, at: i, animated: false) }
        }

        wefax.start()
        // The iPhone (pages): no Zoom menu, the fax pinched instead.
        if pageControl != nil {
            faxView.pinchZooms = true
            faxView.zoom = .normal
        } else {
            faxView.zoom = wefax.zoomIsFull ? .full : .normal
        }
        schedule.station = wefax.currentStation
        autoSlantSwitch?.isOn = wefax.autoSlant
        updateStationButton()
        updateDenoiseButton()
        updateZoomButton()
        updateButtons()
        updateAlignTilt()
        updateFax()
        showPage(0)
    }

    // MARK: Pages (the iPhone)

    @IBAction func pageChanged(_ sender: UISegmentedControl) { showPage(sender.selectedSegmentIndex) }

    /// 0: the fax, 1: the schedule. Nothing without a page control (the
    /// iPad shows both).
    private func showPage(_ i: Int) {
        guard let c = pageControl else { return }
        c.selectedSegmentIndex = i
        faxFrame?.isHidden = i != 0
        scheduleFrame?.isHidden = i != 1
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        wefax.stop()
    }

    // MARK: Fax

    private func buildFax(in f: UIView) {
        f.backgroundColor = .black
        f.layer.cornerRadius = 8
        f.layer.borderWidth = 1
        f.layer.borderColor = DSCStyle.line.cgColor
        f.clipsToBounds = true
        faxView.frame = f.bounds.insetBy(dx: 2, dy: 2)
        faxView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        faxView.onDoubleTap = { [weak self] in self?.setZoom(full: self?.faxView.zoom == .normal) }
        f.addSubview(faxView)

        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor(white: 0, alpha: 0.7)
        statusLabel.layer.cornerRadius = 4
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        f.addSubview(statusLabel)

        ppControl.overrideUserInterfaceStyle = .dark
        ppControl.backgroundColor = UIColor(white: 0.2, alpha: 0.9)
        ppControl.addTarget(self, action: #selector(ppChanged(_:)), for: .valueChanged)
        ppControl.translatesAutoresizingMaskIntoConstraints = false
        ppControl.isHidden = true
        f.addSubview(ppControl)
        NSLayoutConstraint.activate([
            ppControl.topAnchor.constraint(equalTo: f.topAnchor, constant: 10),
            ppControl.trailingAnchor.constraint(equalTo: f.trailingAnchor, constant: -16),
        ])
    }

    /// The fax, or the cleaned one when it is shown.
    private func updateFax() {
        let processed = wefax.processed
        ppControl.isHidden = processed == nil
        ppControl.selectedSegmentIndex = wefax.showsProcessed ? 1 : 0
        if let processed, wefax.showsProcessed {
            faxView.show(processed, rows: processed.height)
        } else {
            faxView.show(wefax.fax.image, rows: wefax.fax.rowCount)
        }
    }

    @objc private func ppChanged(_ sender: UISegmentedControl) {
        wefax.showsProcessed = sender.selectedSegmentIndex == 1
    }

    // MARK: Controls

    @IBAction func autoRX(_ sender: Any) {
        wefax.toggleAuto()
    }

    @IBAction func manualRX(_ sender: Any) {
        wefax.toggleManual()
    }

    @IBAction func clearFax(_ sender: Any) {
        wefax.clear()
    }

    /// One decoder at a time: while one runs the other cannot start.
    private func updateButtons() {
        let mode = wefax.mode
        // Short on the iPhone (pages), whose buttons share a row.
        let short = pageControl != nil
        if let b = autoButton {
            setTitle(b, mode == .auto ? (short ? "Stop" : "Stop Auto RX") : (short ? "Auto" : "Start Auto RX"))
        }
        if let b = manualButton {
            setTitle(b, mode == .manual ? (short ? "Stop" : "Stop Manual RX") : (short ? "Manual" : "Start Manual RX"))
        }
        autoButton?.isEnabled = mode != .manual
        manualButton?.isEnabled = mode != .auto
        clearButton?.isEnabled = wefax.canClear
    }

    @IBAction func alignChanged(_ sender: UIStepper) {
        wefax.setAlign(Int(sender.value))
    }

    @IBAction func tiltChanged(_ sender: UIStepper) {
        wefax.userSetTilt(Int(sender.value))
    }

    private func updateAlignTilt() {
        alignLabel?.text = String(format: "Align %+ld", wefax.fax.align)
        tiltLabel?.text = String(format: "Tilt %+ld", wefax.fax.tilt)
        alignStepper?.value = Double(wefax.fax.align)
        tiltStepper?.value = Double(wefax.fax.tilt)
    }

    private func stationMenu() -> [UIMenuElement] {
        let exact = wefax.exactStationIndex
        let now = WEFAXBroadcast.utcMinute(Date())
        var groups: [(String, [UIAction])] = []
        for (i, s) in wefax.stations.enumerated() {
            let call = s.call.isEmpty ? "" : "\(s.call)  "
            var title = "\(call)\(WEFAXSession.khz(s.hz)) kHz  \(s.place)"
            if let n = WEFAXBroadcast.next(in: s.schedule, now: now) {
                let wait = s.schedule[n].wait(now: now)
                title += wait == 0 ? "   next fax: now"
                    : wait < 60 ? "   next fax in: \(wait) min"
                    : String(format: "   next fax in: %dh%02d", wait / 60, wait % 60)
            }
            let action = UIAction(title: title, subtitle: s.note.isEmpty ? nil : s.note,
                                  state: i == exact ? .on : .off) { [weak self] _ in
                self?.wefax.choose(i)
            }
            if groups.last?.0 == s.country {
                groups[groups.count - 1].1.append(action)
            } else {
                groups.append((s.country, [action]))
            }
        }
        return groups.map { country, actions in
            let current = actions.contains { $0.state == .on }
            return UIMenu(title: country, image: current ? UIImage(systemName: "checkmark") : nil, children: actions)
        }
    }

    @IBAction func autoSlantChanged(_ sender: UISwitch) {
        wefax.autoSlant = sender.isOn
    }

    /// The stations by country, each with its next fax ("next fax in"),
    /// made as the menu opens so the times are current; the one the dial is
    /// exactly on is ticked.
    private func updateStationButton() {
        guard let b = stationButton else { return }
        b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            MainActor.assumeIsolated { done(self?.stationMenu() ?? []) }
        }])
        b.showsMenuAsPrimaryAction = true
        let title: String
        if let s = wefax.currentStation {
            title = "\(s.call.isEmpty ? s.place : s.call)  \(WEFAXSession.khz(s.hz)) kHz"
        } else {
            title = "Station…"
        }
        setTitle(b, title)
    }

    private func updateDenoiseButton() {
        guard let b = denoiseButton else { return }
        let current = wefax.denoise
        b.menu = UIMenu(title: "Classic: the demodulator made for selective fading. "
                            + "Post Proc.: Classic, and every saved fax cleaned by the radio's neural network (NAME_pp.png)",
                        children: WEFAXSession.Denoise.allCases.map { d in
            UIAction(title: d.title, state: d == current ? .on : .off) { [weak self] _ in
                self?.wefax.denoise = d
                self?.updateDenoiseButton()
            }
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, "Denoise: \(current.title)")
    }

    private func updateZoomButton() {
        guard let b = zoomButton else { return }
        let full = wefax.zoomIsFull
        b.menu = UIMenu(title: "Normal: the fax at the width of the view, scrolling. Full: the whole fax. "
                            + "Double tap the fax to switch.",
                        children: [
            UIAction(title: "Normal", state: full ? .off : .on) { [weak self] _ in self?.setZoom(full: false) },
            UIAction(title: "Full", state: full ? .on : .off) { [weak self] _ in self?.setZoom(full: true) },
        ])
        b.showsMenuAsPrimaryAction = true
        setTitle(b, "Zoom: \(full ? "Full" : "Normal")")
    }

    private func setZoom(full: Bool) {
        wefax.zoomIsFull = full
        faxView.zoom = full ? .full : .normal
        updateZoomButton()
    }

    private func setTitle(_ b: UIButton, _ title: String) {
        b.setStyledTitle(title)
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    /// A message at the top left of the fax; seconds nil: until the next.
    private func show(_ text: String, for seconds: Double?) {
        guard let f = faxFrame else { return }
        hideWork?.cancel()
        statusLabel.text = text
        // The iPad leaves room for Original / Processed at the right; the
        // iPhone's fax is too narrow for that.
        let room: CGFloat = pageControl == nil ? 200 : 24
        let size = statusLabel.sizeThatFits(CGSize(width: f.bounds.width - room, height: 40))
        statusLabel.frame = CGRect(x: 12, y: 12, width: size.width, height: size.height)
        statusLabel.autoresizingMask = [.flexibleRightMargin, .flexibleBottomMargin]
        statusLabel.isHidden = false
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusLabel.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
