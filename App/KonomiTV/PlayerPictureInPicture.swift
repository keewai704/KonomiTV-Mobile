import AVFoundation
import Foundation
import ObjectiveC
import UIKit
import VLCKit

/// The block libVLC stores from `pictureInPictureReady`.
typealias PictureInPictureReadyHandler = @convention(block) (AnyObject) -> Void

/// Mirror of VLCKit's `VLCPictureInPictureDrawable` protocol.
///
/// It is declared here, with the same Objective-C name and the same selectors,
/// instead of using the imported protocol: a `UIView` subclass cannot witness
/// the imported requirements from the main actor, and the PiP-ready block's
/// imported convention depends on the `dispatch_block_t` typedef. libVLC only
/// looks the protocol up by name (`conformsToProtocol:`) and then sends the
/// selectors, so a local mirror is all it needs at runtime.
@objc(VLCPictureInPictureDrawable)
nonisolated protocol PlayerPictureInPictureDrawable: NSObjectProtocol {
    /// The object that answers libVLC's PiP playback questions.
    @objc(mediaController)
    func mediaController() -> AnyObject

    /// Receives libVLC's PiP window controller once the video output is ready.
    @objc(pictureInPictureReady)
    func pictureInPictureReady() -> PictureInPictureReadyHandler

    /// Read by libVLC when it creates the PiP controller. Not part of the
    /// header; libVLC asks for it with `respondsToSelector:` and uses YES when
    /// the drawable does not implement it.
    @objc(canStartPictureInPictureAutomaticallyFromInline)
    func canStartPictureInPictureAutomaticallyFromInline() -> Bool
}

/// The playback snapshot picture in picture reads.
///
/// AVKit and libVLC call `mediaTime`, `mediaLength`, `isMediaPlaying` and
/// `isMediaSeekable` synchronously from whatever thread they are on, so they
/// are answered from this lock protected copy instead of main-actor state.
/// `play`, `pause` and `seekBy:completion:` forward to the main actor.
nonisolated final class PlayerPictureInPictureMediaController: NSObject, @unchecked Sendable {
    private struct Snapshot {
        var time: Double = 0
        var length: Double = 0
        var isPlaying = false
        var isSeekable = false
        var allowsAutomaticPictureInPicture = false
    }

    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var windowController: (any VLCPictureInPictureWindowControlling)?

    /// Hop to the main actor before touching the player.
    var onPlay: (@Sendable () -> Void)?
    var onPause: (@Sendable () -> Void)?
    /// The offset is in milliseconds, like libVLC's PiP contract.
    var onSeek: (@Sendable (Int64) -> Void)?
    /// Called with `true` when PiP starts and `false` when it stops.
    var onStateChange: (@Sendable (Bool) -> Void)?
    /// Called when the user taps the PiP window's "return to app" button.
    /// Show the player, then call the completion with `true`; PiP stops
    /// right after it.
    var onRestore: (@Sendable (@escaping @Sendable (Bool) -> Void) -> Void)?

    /// The controller whose player is in the PiP window. Only one player plays
    /// at a time, so the restore hook below looks it up here.
    nonisolated(unsafe) private static weak var current: PlayerPictureInPictureMediaController?

    // MARK: - State (main actor)

    /// Returns whether the playing state, seekability or length changed:
    /// AVKit only reads those again after `invalidatePlaybackState`.
    @discardableResult
    func update(time: Double, length: Double, isPlaying: Bool, isSeekable: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let length = length.isFinite ? max(length, 0) : 0
        let changed = snapshot.isPlaying != isPlaying
            || snapshot.isSeekable != isSeekable
            || snapshot.length != length
        snapshot.time = time.isFinite ? max(time, 0) : 0
        snapshot.length = length
        snapshot.isPlaying = isPlaying
        snapshot.isSeekable = isSeekable
        return changed
    }

    func setAllowsAutomaticPictureInPicture(_ allowed: Bool) {
        lock.lock()
        snapshot.allowsAutomaticPictureInPicture = allowed
        lock.unlock()
    }

    var allowsAutomaticPictureInPicture: Bool {
        lock.lock()
        defer { lock.unlock() }
        return snapshot.allowsAutomaticPictureInPicture
    }

    var hasWindowController: Bool {
        lock.lock()
        defer { lock.unlock() }
        return windowController != nil
    }

    // MARK: - libVLC's window controller

    /// Called from `pictureInPictureReady` (main thread, libVLC prepares the
    /// video output there).
    func attach(pictureInPictureController controller: AnyObject) {
        guard let window = controller as? any VLCPictureInPictureWindowControlling else { return }
        window.stateChangeEventHandler = { [weak self] started in
            self?.onStateChange?(started)
        }
        lock.lock()
        windowController = window
        lock.unlock()
        Self.current = self
        Self.installRestoreHook(on: controller)
        // AVKit read the playback state when libVLC created the controller,
        // often while buffering. It does not ask again by itself, and
        // automatic PiP only starts for media it believes is playing.
        Task { @MainActor [weak self] in
            self?.invalidatePlaybackState()
        }
    }

    /// libVLC's PiP controller is the `AVPictureInPictureController` delegate
    /// but does not implement the restore callback, so AVKit just closes the
    /// window when the user asks to return to the app. This adds the callback
    /// to libVLC's class (once; `class_addMethod` leaves an existing
    /// implementation alone) and sets the delegate again, because AVKit reads
    /// which callbacks the delegate answers when the delegate is set.
    private static func installRestoreHook(on controller: AnyObject) {
        let cls: AnyClass = type(of: controller)
        let selector = NSSelectorFromString(
            "pictureInPictureController:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:")
        let block: @convention(block) (AnyObject, AnyObject, @escaping @convention(block) (Bool) -> Void) -> Void = {
            _, _, completion in
            let done = UncheckedSendable(completion)
            guard let restore = PlayerPictureInPictureMediaController.current?.onRestore else {
                completion(true)
                return
            }
            restore { done.value($0) }
        }
        if class_addMethod(cls, selector, imp_implementationWithBlock(block), "v@:@@?"),
           let ivar = class_getInstanceVariable(cls, "_avPipController"),
           let pip = object_getIvar(controller, ivar) as? NSObject {
            // KVC so this stays off the main actor (attach runs on the main thread anyway).
            let delegate = pip.value(forKey: "delegate")
            pip.setValue(nil, forKey: "delegate")
            pip.setValue(delegate, forKey: "delegate")
        }
    }

    @MainActor
    func startPictureInPicture() {
        currentWindowController?.startPictureInPicture()
    }

    @MainActor
    func stopPictureInPicture() {
        currentWindowController?.stopPictureInPicture()
    }

    /// Must follow every play / pause / seek / length change, otherwise the PiP
    /// window keeps showing the old position and time range.
    @MainActor
    func invalidatePlaybackState() {
        currentWindowController?.invalidatePlaybackState()
    }

    private var currentWindowController: (any VLCPictureInPictureWindowControlling)? {
        lock.lock()
        defer { lock.unlock() }
        return windowController
    }

    // MARK: - VLCPictureInPictureMediaControlling selectors

    @objc func play() {
        onPlay?()
    }

    @objc func pause() {
        onPause?()
    }

    /// libVLC and AVKit expect the completion block to be called; the seek is
    /// applied right afterwards on the main actor.
    @objc(seekBy:completion:)
    func seekBy(_ offset: Int64, completion: (() -> Void)?) {
        completion?()
        onSeek?(offset)
    }

    /// Milliseconds, or `Int64.max` (`VLC_TICK_INVALID`) for live media so
    /// AVKit shows the live time range.
    @objc func mediaLength() -> Int64 {
        let snapshot = currentSnapshot()
        guard snapshot.isSeekable, snapshot.length > 0 else { return Int64.max }
        return Int64((snapshot.length * 1000).rounded())
    }

    @objc func mediaTime() -> Int64 {
        Int64((currentSnapshot().time * 1000).rounded())
    }

    @objc func isMediaSeekable() -> Bool {
        currentSnapshot().isSeekable
    }

    @objc func isMediaPlaying() -> Bool {
        currentSnapshot().isPlaying
    }

    private func currentSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }
}

/// The view libVLC renders the video into.
///
/// libVLC adds its own window view (`VLCVideoUIView`) as a subview of this
/// drawable and places the letterboxed picture inside it. That window view is
/// created when the video output opens, with the bounds this drawable had at
/// that moment, and is only added to the hierarchy later; its autoresizing mask
/// therefore cannot repair a resize in between, so this container stretches it
/// to its own bounds (see `didAddSubview(_:)` and `layoutSubviews()`). It also
/// carries the picture-in-picture selectors libVLC looks for.
///
/// It does not declare `VLCDrawable`: that protocol's `bounds` is a method,
/// which UIView's `bounds` property cannot witness in Swift. libVLC never
/// checks the conformance; it only sends `addSubview:` and `bounds`, which
/// every UIView answers.
@MainActor
final class PlayerDrawableView: UIView, PlayerPictureInPictureDrawable {
    /// Shared with libVLC's PiP window controller.
    let pipMedia = PlayerPictureInPictureMediaController()

    private var lastPicture: Int?

    private var displayLayer: AVSampleBufferDisplayLayer? {
        func find(_ layer: CALayer) -> AVSampleBufferDisplayLayer? {
            if let l = layer as? AVSampleBufferDisplayLayer { return l }
            for l in layer.sublayers ?? [] { if let found = find(l) { return found } }
            return nil
        }
        return find(layer)
    }

    /// Drops the pictures that wait in the display layer.
    ///
    /// libVLC stamps each picture with its display time and never flushes the
    /// layer. A picture stamped far ahead (pausing right after a seek does
    /// that) holds back every later one: the clock and the sound go on while
    /// the picture stands still. The picture on screen stays.
    func flushPictures() {
        guard let layer = displayLayer else { return }
        // libVLC enqueues under the same lock.
        objc_sync_enter(layer)
        layer.sampleBufferRenderer.flush()
        objc_sync_exit(layer)
    }

    /// Call every few seconds while playing. Flushes when the picture on
    /// screen has not changed since the last call; harmless on a still scene.
    func flushIfFrozen() {
        let picture = displayLayer?.sampleBufferRenderer.displayedPixelBuffer().map { $0.withUnsafeBuffer { Self.digest($0) } }
        if let picture, picture == lastPicture { flushPictures() }
        lastPicture = picture
    }

    /// A hash of a sparse sample of the first plane.
    private static func digest(_ buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = CVPixelBufferIsPlanar(buffer)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let length = stride * CVPixelBufferGetHeight(buffer)
        var hasher = Hasher()
        for i in Swift.stride(from: 0, to: length, by: max(1, length / 4999)) {
            hasher.combine(base.load(fromByteOffset: i, as: UInt8.self))
        }
        return hasher.finalize()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Stretches libVLC's window view, which libVLC creates with the bounds
    /// this drawable had when the video output opened and only adds here later
    /// (the drawable is usually resized in between, e.g. from zero to the final
    /// size). Its autoresizing mask only follows deltas from the moment it
    /// becomes a subview, so the stale frame has to be replaced here.
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        stretch(subview)
    }

    /// Keeps libVLC's window view at the size of this drawable.
    ///
    /// libVLC's window view reports `bounds.size * contentScaleFactor` from its
    /// own layout to the video output, which computes the letterboxed place and
    /// frames its picture view from it. Stretching the window view to these
    /// bounds is therefore what makes the picture follow a fullscreen toggle, a
    /// window resize in Split View or Stage Manager, and a rotation; the picture
    /// stays where libVLC put it inside the window view. No sublayers are
    /// touched: the picture is a view, nested one level deeper.
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews where subview.frame != bounds {
            stretch(subview)
        }
    }

    /// Fills these bounds with `subview` without animating the change, and asks
    /// it to lay its own contents out again at the new size.
    private func stretch(_ subview: UIView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        subview.frame = bounds
        CATransaction.commit()
        subview.setNeedsLayout()
    }

    // MARK: - PlayerPictureInPictureDrawable (VLCPictureInPictureDrawable)

    nonisolated func mediaController() -> AnyObject {
        pipMedia
    }

    nonisolated func pictureInPictureReady() -> PictureInPictureReadyHandler {
        // The block is called on libVLC's main-thread video output setup; the
        // media controller stores the window controller behind its lock.
        let media = pipMedia
        return { controller in
            media.attach(pictureInPictureController: controller)
        }
    }

    nonisolated func canStartPictureInPictureAutomaticallyFromInline() -> Bool {
        pipMedia.allowsAutomaticPictureInPicture
    }
}

nonisolated private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
