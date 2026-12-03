#if DEBUG
import SwiftUI
import UIKit

/// `-ManakoScrollBench <extension pkg> <translate 0|1>`: opens the reader in webtoon mode and scrolls it
/// programmatically (down, back up, down again), timing every display-link callback. Reports frame pacing per
/// phase as `MANAKO_SELFTEST SCROLL …` lines, so reader changes can be compared on a ProMotion device.
/// Measures main-thread frame delivery (layout, image commits, SwiftUI updates), not GPU time.
struct ScrollBenchProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ScrollBenchView { ScrollBenchView() }
    func updateUIView(_ v: ScrollBenchView, context: Context) {}
}

final class ScrollBenchView: UIView {
    private struct Phase { let name: String; let speed: CGFloat; let seconds: Double }
    /// pt/s: a steady read, a fast flick back to the top, then the same read again with everything cached.
    private let phases = DebugHooks.args.contains("-ManakoBenchNearEnd")
        // Chapter-crossing run: far enough down to go through the next chapter's start.
        ? [Phase(name: "down-cross", speed: 2400, seconds: 12)]
        : [Phase(name: "down-cold", speed: 1200, seconds: 12),
                          Phase(name: "up-fast", speed: -3000, seconds: 5),
                          Phase(name: "down-warm", speed: 1200, seconds: 12)]
    private var link: CADisplayLink?
    private weak var scroll: UIScrollView?
    private var started = false
    private var phase = -1
    private var phaseStart: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var deltas: [Double] = []
    private var intervals: [Double] = []
    private var travelled: CGFloat = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !started else { return }
        started = true
        isUserInteractionEnabled = false
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))   // first pages on screen
            self.begin()
        }
    }

    private func begin() {
        var v: UIView? = superview
        while let s = v, !(s is UIScrollView) { v = s.superview }
        guard let sv = v as? UIScrollView else { print("MANAKO_SELFTEST SCROLL FAIL: no UIScrollView above the probe"); return }
        scroll = sv
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        print("MANAKO_SELFTEST SCROLL START maxFPS=\(window?.screen.maximumFramesPerSecond ?? 0) content=\(Int(sv.contentSize.height))pt")
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let sv = scroll else { return }
        let now = l.timestamp
        if phase < 0 { phase = 0; phaseStart = now; last = now; return }
        let dt = now - last
        last = now
        deltas.append(dt)
        intervals.append(l.targetTimestamp - l.timestamp)
        let p = phases[phase]
        let maxY = max(0, sv.contentSize.height - sv.bounds.height)
        let y = min(max(0, sv.contentOffset.y + p.speed * dt), maxY)
        travelled += abs(y - sv.contentOffset.y)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
        // Tell the scroll view's delegate, as a finger drag would: SwiftUI's scroll observers (visibility,
        // position) are driven from it and ignore bare offset changes.
        sv.delegate?.scrollViewDidScroll?(sv)
        if now - phaseStart >= p.seconds {
            report(p)
            DebugHooks.placeholdersShown = 0; deltas.removeAll(keepingCapacity: true); intervals.removeAll(keepingCapacity: true); travelled = 0
            phase += 1; phaseStart = now
            if phase >= phases.count {
                l.invalidate(); link = nil
                DebugHooks.scrollBenchFinished()
                print("MANAKO_SELFTEST SCROLL DONE")
            }
        }
    }

    private func report(_ p: Phase) {
        guard !deltas.isEmpty else { return }
        let sorted = deltas.sorted()
        func q(_ f: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * f))] * 1000 }
        let interval = intervals.sorted()[intervals.count / 2]
        let total = deltas.reduce(0, +)
        // A frame is a hitch when it took at least 1.5 refresh intervals; hitch time is what it took beyond one.
        let late = deltas.filter { $0 > interval * 1.5 }
        let hitchMs = late.reduce(0) { $0 + ($1 - interval) } * 1000
        let f = { (v: Double) in String(format: "%.1f", v) }
        print("MANAKO_SELFTEST SCROLL \(p.name): frames=\(deltas.count) fps=\(f(Double(deltas.count) / total)) " +
              "interval=\(f(interval * 1000))ms p50=\(f(q(0.5))) p95=\(f(q(0.95))) p99=\(f(q(0.99))) max=\(f(sorted.last! * 1000))ms " +
              "hitches=\(late.count) hitchMsPerSec=\(f(hitchMs / total)) over16ms=\(deltas.filter { $0 > 0.0167 }.count) " +
              "over33ms=\(deltas.filter { $0 > 0.0334 }.count) travelled=\(Int(travelled))pt placeholders=\(DebugHooks.placeholdersShown) memMB=\(Self.footprintMB())")
    }

    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : -1
    }
}
#endif
