import SwiftUI
import UIKit

/// Webtoon autoscroll (TachiyomiSY): moves the strip's scroll view at a steady speed, one display frame at a time.
/// Sits in the strip's background and finds the scroll view above it. Waits while a finger is on the strip or it's
/// still gliding from a flick, then carries on from there.
struct AutoScrollDriver: UIViewRepresentable {
    var running: Bool
    /// Points per second.
    var speed: Double
    /// Reached the bottom.
    var onEnd: () -> Void

    func makeUIView(context: Context) -> AutoScrollView { AutoScrollView() }
    func updateUIView(_ v: AutoScrollView, context: Context) {
        v.speed = speed
        v.onEnd = onEnd
        v.setRunning(running)
    }
    static func dismantleUIView(_ v: AutoScrollView, coordinator: ()) { v.setRunning(false) }
}

final class AutoScrollView: UIView {
    var speed: Double = 80
    var onEnd: () -> Void = {}
    private var link: CADisplayLink?
    private weak var scroll: UIScrollView?
    private var last: CFTimeInterval = 0
    /// Sub-point movement carried over between frames (slow speeds move less than a pixel a frame).
    private var carry: CGFloat = 0

    override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
    required init?(coder: NSCoder) { fatalError() }

    func setRunning(_ on: Bool) {
        if on, link == nil {
            var v: UIView? = superview
            while let s = v, !(s is UIScrollView) { v = s.superview }
            guard let sv = v as? UIScrollView else { return }
            scroll = sv
            last = 0; carry = 0
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
            UIApplication.shared.isIdleTimerDisabled = true
        } else if !on, let l = link {
            l.invalidate(); link = nil
            UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.object(forKey: SettingsKeys.keepScreenOn) as? Bool ?? true
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let sv = scroll else { return }
        defer { last = l.timestamp }
        guard last > 0, !sv.isTracking, !sv.isDecelerating else { return }
        let dt = min(l.timestamp - last, 0.05)
        let maxY = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        carry += CGFloat(speed * dt)
        // Move in whole device pixels so text doesn't shimmer.
        let scale = window?.screen.scale ?? 3
        let step = (carry * scale).rounded(.down) / scale
        guard step > 0 else { return }
        carry -= step
        let y = min(sv.contentOffset.y + step, maxY)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
        // As a finger drag would: SwiftUI's scroll observers (current page, next chapter loading) listen here.
        sv.delegate?.scrollViewDidScroll?(sv)
        if y >= maxY { onEnd() }
    }
}
