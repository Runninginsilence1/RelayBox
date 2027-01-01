import SwiftUI
import UIKit

/// Attaches a Douyin/Xiaohongshu-style fullscreen right-swipe interactive pop gesture
/// to the enclosing UINavigationController using 100% public UIKit APIs.
struct FullscreenSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EnablerHostVC {
        EnablerHostVC()
    }

    func updateUIViewController(_ uiViewController: EnablerHostVC, context: Context) {}

    final class EnablerHostVC: UIViewController {
        private var controller: FullscreenPopController?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfNeeded()
        }

        private func attachIfNeeded() {
            guard controller == nil, let nav = navigationController else { return }
            let ctrl = FullscreenPopController(navigationController: nav)
            self.controller = ctrl
        }
    }
}

private final class FullscreenPopController: NSObject, UIGestureRecognizerDelegate, UINavigationControllerDelegate {
    private weak var nav: UINavigationController?
    private weak var originalDelegate: UINavigationControllerDelegate?
    private var interactiveTransition: UIPercentDrivenInteractiveTransition?
    private let panGesture = UIPanGestureRecognizer()

    init(navigationController: UINavigationController) {
        self.nav = navigationController
        super.init()

        // Preserve SwiftUI's internal delegate if present, and become the delegate for pop transitions.
        if navigationController.delegate !== self {
            self.originalDelegate = navigationController.delegate
            navigationController.delegate = self
        }

        // Disable the narrow edge-only recognizer so our fullscreen recognizer drives everything cleanly.
        navigationController.interactivePopGestureRecognizer?.isEnabled = false

        panGesture.addTarget(self, action: #selector(handlePan(_:)))
        panGesture.delegate = self
        panGesture.maximumNumberOfTouches = 1
        navigationController.view.addGestureRecognizer(panGesture)
    }

    deinit {
        if let nav, nav.delegate === self {
            nav.delegate = originalDelegate
        }
        nav?.view.removeGestureRecognizer(panGesture)
    }

    // MARK: - UIGestureRecognizerDelegate (conflict resolution)

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav, nav.viewControllers.count > 1 else { return false }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }

        // Only trigger on clearly rightward horizontal swipes (angle lock prevents fighting vertical scroll).
        let vel = pan.velocity(in: nav.view)
        if vel.x <= 0 { return false }
        if abs(vel.x) < abs(vel.y) * 1.35 { return false }

        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Yield to nested horizontal scroll views unless they are already at the leftmost edge.
        if let scrollView = otherGestureRecognizer.view as? UIScrollView {
            let isHorizontal = scrollView.contentSize.width > scrollView.bounds.width + 1
            if isHorizontal && scrollView.contentOffset.x > 1 {
                return false
            }
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Never fight vertical scroll views once our horizontal gesture begins.
        false
    }

    // MARK: - Interactive Gesture Handling

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let nav, let view = nav.view else { return }
        let width = max(view.bounds.width, 1)
        let translation = pan.translation(in: view)
        let velocity = pan.velocity(in: view)
        let progress = max(0, min(1, translation.x / width))

        switch pan.state {
        case .began:
            let interactive = UIPercentDrivenInteractiveTransition()
            interactive.completionCurve = .easeOut
            self.interactiveTransition = interactive
            nav.popViewController(animated: true)

        case .changed:
            interactiveTransition?.update(progress)

        case .ended, .cancelled:
            guard let interactive = interactiveTransition else { return }
            let shouldFinish = pan.state == .ended && (progress > 0.32 || velocity.x > 550)
            if shouldFinish {
                interactive.completionSpeed = 1.15
                interactive.finish()
            } else {
                interactive.completionSpeed = 0.85
                interactive.cancel()
            }
            interactiveTransition = nil

        default:
            break
        }
    }

    // MARK: - UINavigationControllerDelegate

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        if operation == .pop && interactiveTransition != nil {
            return FullscreenSlidePopAnimator()
        }
        return originalDelegate?.navigationController?(
            navigationController,
            animationControllerFor: operation,
            from: fromVC,
            to: toVC
        )
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        if animationController is FullscreenSlidePopAnimator {
            return interactiveTransition
        }
        return originalDelegate?.navigationController?(
            navigationController,
            interactionControllerFor: animationController
        )
    }
}

/// Smooth 1:1 tracking slide-out with underlying -30% parallax and subtle dimming/edge shadow.
private final class FullscreenSlidePopAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        0.32
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        guard let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }

        let container = transitionContext.containerView
        let width = container.bounds.width
        let finalToFrame = transitionContext.finalFrame(for: transitionContext.viewController(forKey: .to)!)

        toView.frame = finalToFrame.offsetBy(dx: -width * 0.30, dy: 0)
        container.insertSubview(toView, belowSubview: fromView)

        let dimView = UIView(frame: container.bounds)
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        container.insertSubview(dimView, aboveSubview: toView)

        // Subtle left edge shadow on the outgoing page for depth.
        fromView.layer.shadowColor = UIColor.black.cgColor
        fromView.layer.shadowOpacity = 0.22
        fromView.layer.shadowRadius = 12
        fromView.layer.shadowOffset = CGSize(width: -4, height: 0)

        let duration = transitionDuration(using: transitionContext)
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveLinear],
            animations: {
                fromView.frame = finalToFrame.offsetBy(dx: width, dy: 0)
                toView.frame = finalToFrame
                dimView.alpha = 0
            },
            completion: { _ in
                dimView.removeFromSuperview()
                fromView.layer.shadowOpacity = 0
                if transitionContext.transitionWasCancelled {
                    toView.frame = finalToFrame
                }
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            }
        )
    }
}
