import AppKit
import X6100Kit

/// Takes the scope's place while FT8/FT4/FT2 is open: the audio waterfall
/// (FTxWaterfallView), fed by FTxContextViewController.
///
/// XIB: FTxWaterfallViewController.xib, optional. Without it the view is
/// built in code: the waterfall inside a FrameView, as the scope's.
///   - waterfallView: Custom View, class FTxWaterfallView
final class FTxWaterfallViewController: PanelViewController {
    @IBOutlet weak var waterfallView: FTxWaterfallView?

    override func loadView() {
        guard !hasInterface else { return super.loadView() }
        let frame = FrameView(frame: NSRect(x: 0, y: 0, width: 1004, height: 150))
        frame.cornerRadius = 18
        let waterfall = FTxWaterfallView(frame: frame.bounds.insetBy(dx: 2, dy: 2))
        waterfall.autoresizingMask = [.width, .height]
        frame.addSubview(waterfall)
        waterfallView = waterfall
        view = frame
    }
}
