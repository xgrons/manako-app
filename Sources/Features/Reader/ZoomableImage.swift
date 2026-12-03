import SwiftUI
import UIKit

/// A page image in a UIScrollView: pinch to zoom (1–4×), double-tap to zoom in/out at the tap point,
/// and a single tap reported as a horizontal fraction (0…1) so the reader can map tap zones.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onSingleTap: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = FitScrollView()
        sv.onLayout = { [weak coordinator = context.coordinator] in coordinator?.layout() }
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 4
        sv.bouncesZoom = true
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .clear

        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        sv.addSubview(iv)
        context.coordinator.imageView = iv
        context.coordinator.scrollView = sv

        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        sv.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        single.require(toFail: double)
        sv.addGestureRecognizer(single)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            sv.zoomScale = 1
        }
        context.coordinator.layout()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        var onSingleTap: (CGFloat) -> Void = { _ in }
        private var lastBounds: CGSize = .zero

        /// Fit the image inside the scroll view's bounds and centre it (re-run on every bounds change).
        func layout() {
            guard let sv = scrollView, let iv = imageView, let img = iv.image, sv.bounds.width > 0 else { return }
            if sv.bounds.size != lastBounds || (sv.zoomScale == 1 && !sv.isZooming && !sv.isZoomBouncing) {
                lastBounds = sv.bounds.size
                let s = min(sv.bounds.width / img.size.width, sv.bounds.height / img.size.height)
                let fit = CGSize(width: img.size.width * s, height: img.size.height * s)
                iv.frame = CGRect(origin: .zero, size: fit)
                sv.contentSize = fit
            }
            center()
        }

        private func center() {
            guard let sv = scrollView, let iv = imageView else { return }
            let dx = max(0, (sv.bounds.width - iv.frame.width) / 2)
            let dy = max(0, (sv.bounds.height - iv.frame.height) / 2)
            sv.contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = scrollView, let iv = imageView else { return }
            if sv.zoomScale > 1.01 {
                sv.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: iv)
                let scale: CGFloat = 2.5
                let size = CGSize(width: sv.bounds.width / scale, height: sv.bounds.height / scale)
                sv.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }

        @objc func singleTap(_ g: UITapGestureRecognizer) {
            guard let sv = scrollView, sv.bounds.width > 0 else { return }
            onSingleTap(g.location(in: sv).x / sv.bounds.width - sv.contentOffset.x / sv.bounds.width)
        }
    }
}

/// Calls back from layoutSubviews so the image is fitted once UIKit has given the view real bounds.
final class FitScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    private var lastSize: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize {
            lastSize = bounds.size
            onLayout?()
        }
    }
}
