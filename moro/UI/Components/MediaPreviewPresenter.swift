//
//  MediaPreviewPresenter.swift
//  moro
//
//  Opens the fullscreen image viewer from UIKit, above whatever is on screen.
//

import SwiftUI
import UIKit

/// The viewer used to be a `fullScreenCover` on the post's media grid. Posts live in lazy
/// lists (timelines, profiles, search cells), and rotating relayouts them: when the post that
/// opened the viewer left the loaded rows, SwiftUI removed its grid and closed the viewer
/// with it — so rotating closed the viewer for posts near the top or bottom of the screen.
///
/// Presented from the top view controller, the viewer no longer depends on that post staying
/// loaded. It zooms from and back to the thumbnail with the same system transition, using
/// the thumbnail's `MediaPreviewSource` anchor while it is on screen.
@MainActor
enum MediaPreviewPresenter {
    /// Returns false when there is nothing to present from; the caller then falls back to
    /// presenting the viewer itself.
    @discardableResult
    static func present(
        attachments: [Status.Attachment],
        initialIndex: Int,
        sourceID: String,
        theme: MoroTheme,
        dynamicTypeSize: DynamicTypeSize,
        post: MediaPreviewPost? = nil
    ) -> Bool {
        guard let presenter = topViewController(), !(presenter is MediaPreviewHostingController)
        else { return false }

        let controller = MediaPreviewHostingController(rootView: AnyView(EmptyView()))
        post?.closeBeforeAction = { [weak controller] action in controller?.close(completion: action) }
        controller.rootView = AnyView(
            ImagePreviewView(attachments: attachments, initialIndex: initialIndex, post: post) { [weak controller] in
                controller?.close()
            }
            // A UIKit-presented host does not inherit the post's SwiftUI environment.
            .moroTheme(theme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.settingsContext, post?.settingsContext ?? SettingsContext())
        )
        controller.modalPresentationStyle = .fullScreen
        controller.modalPresentationCapturesStatusBarAppearance = true
        controller.preferredTransition = .zoom { _ in
            MediaPreviewSourceRegistry.shared.view(for: sourceID)
        }
        controller.prepareForPresentation(in: presenter)
        presenter.present(controller, animated: true)
        return true
    }

    private static func topViewController() -> UIViewController? {
        UIApplication.shared.moroTopViewController()
    }
}

/// Hosts one viewer presentation.
final class MediaPreviewHostingController: UIHostingController<AnyView> {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    private let backdropColor: UIColor

    override init(rootView: AnyView) {
        self.backdropColor = .black
        super.init(rootView: rootView)
    }

    init(rootView: AnyView, backgroundColor: UIColor) {
        self.backdropColor = backgroundColor
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = backdropColor
    }

    /// Sizes and lays out the hosted preview before UIKit opens its presentation
    /// animation transaction, preventing cold-launch first layout from animating
    /// out of `(0, 0)`.
    func prepareForPresentation(in presenter: UIViewController) {
        let targetBounds = presenter.view.window?.bounds ?? presenter.view.bounds
        guard targetBounds.width > 0, targetBounds.height > 0 else { return }
        UIView.performWithoutAnimation {
            loadViewIfNeeded()
            view.frame = targetBounds
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    var onClosed: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { finishClose() }
    }

    func close(completion: (() -> Void)? = nil) {
        guard presentingViewController != nil, !isBeingDismissed else { return }
        dismiss(animated: true) {
            self.finishClose()
            completion?()
        }
    }

    private func finishClose() {
        let action = onClosed
        onClosed = nil
        action?()
    }
}

/// Weak lookup from attachment ID to the on-screen thumbnail the viewer zooms from.
@MainActor
final class MediaPreviewSourceRegistry {
    // Avoid synthesized isolated teardown on the iOS 26.0–26.2 concurrency runtime.
    nonisolated deinit {}

    static let shared = MediaPreviewSourceRegistry()
    private let views = NSMapTable<NSString, UIView>.strongToWeakObjects()

    func register(_ view: UIView, for id: String) {
        views.setObject(view, forKey: id as NSString)
    }

    /// The thumbnail only while it is in a window; otherwise the system uses its default
    /// (non-zoom) animation, e.g. after rotating moved the post off screen.
    func view(for id: String) -> UIView? {
        guard let view = views.object(forKey: id as NSString), view.window != nil else { return nil }
        return view
    }
}

/// An invisible view filling a thumbnail, registered as the viewer's zoom source.
struct MediaPreviewSource: UIViewRepresentable {
    let id: String
    var cornerRadius: CGFloat = 0

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        MediaPreviewSourceRegistry.shared.register(view, for: id)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        view.layer.cornerRadius = cornerRadius
        MediaPreviewSourceRegistry.shared.register(view, for: id)
    }
}
