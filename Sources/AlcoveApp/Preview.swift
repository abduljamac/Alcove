import AVFoundation
import AlcoveKit
import AppKit
import ScreenCaptureKit

// Keep the frame path off the main thread. Renderers consume the same sample buffer.
// There is no per-frame image conversion, timer, file or application-side frame queue.
final class Frames: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "local.alcove.frames", qos: .userInteractive)
    private var renderers: [AVSampleBufferVideoRenderer] = []
    private var last: CMSampleBuffer?
    var failure: ((SCStream, Error) -> Void)?

    func show(_ outputs: [AVSampleBufferVideoRenderer]) {
        queue.async { [self] in
            for r in renderers where !outputs.contains(r) { r.flush(removingDisplayedImage: true) {} }
            if let last {
                for r in outputs where !renderers.contains(r) && r.isReadyForMoreMediaData { r.enqueue(last) }
            }
            // Keep one frame after closing, so a preview reopens on a picture instead of a blank.
            renderers = outputs
        }
    }
    /// Shows the last picture at once. Live frames follow when capture starts.
    func prime(_ r: AVSampleBufferVideoRenderer) {
        queue.async { [self] in
            if let last, r.isReadyForMoreMediaData { r.enqueue(last) }
        }
    }
    func forget() { queue.async { self.last = nil } }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.failure?(stream, error) }
    }
    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .screen, !renderers.isEmpty, sampleBuffer.isValid, sampleBuffer.imageBuffer != nil,
            let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        last = sampleBuffer
        for renderer in renderers {
            if renderer.status == .failed { renderer.flush() }
            if renderer.isReadyForMoreMediaData { renderer.enqueue(sampleBuffer) }
        }
    }
}

@MainActor final class PreviewHub {
    private let frames = Frames()
    private let views = NSHashTable<MonitorView>.weakObjects()
    private var stream: SCStream?
    private var current: PreviewSpec?
    private(set) var pixelWidth = 0
    var streamLabel: String? {
        guard let current, stream != nil else { return nil }
        return "\(pixelWidth)×\(pixelWidth*9/16) · up to \(current.fps) fps"
    }
    private var pending: Task<Void, Never>?
    private var running = false
    private var dirty = false
    var display: CGDirectDisplayID? { didSet { refresh() } }
    var onFailure: ((String) -> Void)?
    private(set) var problem: String?

    init() {
        frames.failure = { [weak self] source, error in
            guard let self, stream === source else { return }
            stream = nil
            current = nil
            fail(error.localizedDescription)
        }
    }
    private func fail(_ text: String) {
        guard problem != text else { return }
        problem = text
        frames.show([])
        views.allObjects.forEach { $0.message(text) }
        onFailure?(text)
    }
    func add(_ view: MonitorView) {
        views.add(view)
        refresh()
    }
    func prime(_ view: MonitorView) {
        guard pixelWidth > 0, problem == nil else { return }
        frames.prime(view.video.sampleBufferRenderer)
        view.message(nil)
    }
    func retry() {
        problem = nil
        refresh()
    }
    func refresh() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled, let self else { return }
            dirty = true
            guard !running else { return }
            running = true
            while dirty {
                dirty = false
                await reconcile()
            }
            running = false
        }
    }
    private func reconcile() async {
        let visible = views.allObjects.filter { $0.isShown }
        guard let display, let spec = PreviewSpec.combined(visible.map(\.spec)), problem == nil else {
            frames.show([])
            let old = stream
            current = nil
            stream = nil
            try? await old?.stopCapture()
            if let problem { visible.forEach { $0.message(problem) } }
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            fail("Allow Screen Recording to preview")
            return
        }
        frames.show(visible.map { $0.video.sampleBufferRenderer })
        visible.forEach { $0.message(nil) }
        if spec == current { return }
        do {
            let config = SCStreamConfiguration()
            let nativeWidth = CGDisplayCopyDisplayMode(display)?.pixelWidth ?? spec.width
            config.width = min(nativeWidth, spec.width)
            config.height = config.width * 9 / 16
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(spec.fps))
            config.queueDepth = 3
            config.showsCursor = true
            config.capturesAudio = false
            if let stream {
                try await stream.updateConfiguration(config)
            } else {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: true)
                guard display == self.display else { return }
                guard let screen = content.displays.first(where: { $0.displayID == display }),
                    CGDisplayIsInMirrorSet(display) == 0, display != CGMainDisplayID()
                else {
                    throw Problem("Virtual screen unavailable")
                }
                let filter = SCContentFilter(display: screen, excludingWindows: [])
                let capture = SCStream(filter: filter, configuration: config, delegate: frames)
                try capture.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
                stream = capture
                try await capture.startCapture()
            }
            pixelWidth = config.width
            current = spec
        } catch {
            let failed = stream
            current = nil
            stream = nil
            try? await failed?.stopCapture()
            if self.display != nil { fail(error.localizedDescription) }
        }
    }
    func stop() {
        display = nil
        pixelWidth = 0
        frames.show([])
        frames.forget()
        let old = stream
        stream = nil
        current = nil
        Task { try? await old?.stopCapture() }
    }
}

final class MonitorView: NSView {
    let video = AVSampleBufferDisplayLayer()
    private let label = NSTextField(labelWithString: "Preparing preview…")
    private let hub: PreviewHub
    private let active: Bool
    private var lastSize = CGSize.zero
    var isShown: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    }
    var spec: PreviewSpec {
        PreviewSpec(width: Int(bounds.width * (window?.backingScaleFactor ?? 1)), active: active)
    }
    init(_ hub: PreviewHub, active: Bool) {
        self.hub = hub
        self.active = active
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspect
        layer?.addSublayer(video)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        hub.add(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    func message(_ text: String?) {
        if label.isHidden == (text == nil) && label.stringValue == (text ?? "") { return }
        label.stringValue = text ?? ""
        label.isHidden = text == nil
        label.toolTip = text
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        if let window {
            hub.prime(self)
            nc.addObserver(
                self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                nc.addObserver(
                    self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        hub.refresh()
    }
    @objc private func changed() { hub.refresh() }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
        label.frame = NSRect(x: 8, y: bounds.midY - 11, width: max(1, bounds.width - 16), height: 22)
        if lastSize != bounds.size {
            lastSize = bounds.size
            hub.refresh()
        }
    }
}
