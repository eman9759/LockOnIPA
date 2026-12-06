import SwiftUI
import AVFoundation
import Vision
import CoreMotion
import Photos

// MARK: - Helpers

enum Haptics {
    static func impact(_ s: UIImpactFeedbackGenerator.FeedbackStyle = .light) { UIImpactFeedbackGenerator(style: s).impactOccurred() }
    static func tick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

extension Color { static let lockYellow = Color(red: 1.0, green: 0.839, blue: 0.039) } // #FFD60A

extension CGRect {
    var area: CGFloat { width * height }
    func lerp(to o: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: minX + (o.minX - minX) * t, y: minY + (o.minY - minY) * t,
               width: width + (o.width - width) * t, height: height + (o.height - height) * t)
    }
}

// MARK: - Value types

enum AspectOption: String, CaseIterable, Identifiable {
    case r34 = "3:4", r45 = "4:5", r11 = "1:1", r916 = "9:16"
    var id: String { rawValue }
    var ratio: CGFloat { // width / height (portrait)
        switch self {
        case .r34: return 3.0 / 4.0
        case .r45: return 4.0 / 5.0
        case .r11: return 1.0
        case .r916: return 9.0 / 16.0
        }
    }
    var next: AspectOption { let a = Self.allCases; return a[(a.firstIndex(of: self)! + 1) % a.count] }
}

enum FlashOption: CaseIterable {
    case auto, on, off
    var avMode: AVCaptureDevice.FlashMode { switch self { case .auto: return .auto; case .on: return .on; case .off: return .off } }
    var symbol: String { switch self { case .auto: return "bolt.badge.a.fill"; case .on: return "bolt.fill"; case .off: return "bolt.slash.fill" } }
    var next: FlashOption { let a = Self.allCases; return a[(a.firstIndex(of: self)! + 1) % a.count] }
}

struct ZoomPreset: Identifiable, Equatable {
    let display: CGFloat   // what the user sees (0.5x, 1x, 2x…)
    let factor: CGFloat    // AVCaptureDevice.videoZoomFactor
    var id: CGFloat { display }
    var label: String { String(format: "%g", Double(display)) + "x" }
}

enum FrameState { case idle, editing, locked }

enum Guidance: Equatable {
    case moveLeft, moveRight, moveUp, moveDown, zoomIn, zoomOut, perfect, lost
    var text: String {
        switch self {
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .perfect: return "Perfect"
        case .lost: return "Tracking lost"
        }
    }
    var symbol: String {
        switch self {
        case .moveLeft: return "arrow.left"
        case .moveRight: return "arrow.right"
        case .moveUp: return "arrow.up"
        case .moveDown: return "arrow.down"
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .perfect: return "checkmark.circle.fill"
        case .lost: return "exclamationmark.triangle"
        }
    }
}

enum PoseFeedback: Equatable {
    case idle, noBody, panLeft, panRight, stepBack, moveCloser, aligned
    var text: String {
        switch self {
        case .idle: return ""
        case .noBody: return "No person in view"
        case .panLeft: return "Pan left"
        case .panRight: return "Pan right"
        case .stepBack: return "Step back"
        case .moveCloser: return "Move closer"
        case .aligned: return "Aligned"
        }
    }
}

/// Fast-changing values live in their own object so only the small views that need them re-render
/// (the main ContentView does not redraw 30×/s while tracking).
final class LiveState: ObservableObject {
    @Published var trackedRect: CGRect = .zero
    @Published var guidance: Guidance? = nil
    @Published var levelAngle: Double = 0
    @Published var levelVisible = true
    @Published var bodyPoints: [CGPoint] = []
    @Published var poseFeedback: PoseFeedback = .idle
    @Published var isoText = "—"
    @Published var shutterText = "—"
}

// MARK: - Coordinate mapping
//
// Three coordinate systems are involved:
//   1. Vision      : normalized 0…1, origin BOTTOM-left, relative to the (upright) pixel buffer.
//   2. Image       : normalized 0…1, origin TOP-left, same buffer (this is Vision with y flipped).
//   3. SwiftUI view: points, origin TOP-left, where the preview layer shows the buffer with
//                    .resizeAspectFill (scaled up uniformly to cover the screen, overflow cropped).
//
// We rotate the video connection to 90° so buffers are already portrait-upright, which lets us run
// Vision with orientation .up and skip any axis swapping. We deliberately do the aspect-fill math
// ourselves instead of previewLayer.layerRectConverted(fromMetadataOutputRect:): metadata-output
// space is defined relative to the sensor's native LANDSCAPE orientation, so using it with upright
// Vision rects needs an extra 90° axis swap that is easy to get wrong. This is the same transform
// the layer applies, and it is also reused for tap-to-focus and for cropping the saved photo.
struct ViewfinderMapper {
    var view: CGSize
    var image: CGSize // upright buffer / photo size in pixels

    private var scale: CGFloat {
        guard image.width > 0, image.height > 0 else { return 1 }
        return max(view.width / image.width, view.height / image.height)
    }
    private var origin: CGPoint { CGPoint(x: (view.width - image.width * scale) / 2, y: (view.height - image.height * scale) / 2) }

    func imageToView(_ n: CGRect) -> CGRect {
        let s = scale, o = origin
        return CGRect(x: o.x + n.minX * image.width * s, y: o.y + n.minY * image.height * s,
                      width: n.width * image.width * s, height: n.height * image.height * s)
    }
    func viewToImage(_ r: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let s = scale, o = origin
        return CGRect(x: (r.minX - o.x) / (image.width * s), y: (r.minY - o.y) / (image.height * s),
                      width: r.width / (image.width * s), height: r.height / (image.height * s))
    }
    func visionToView(_ v: CGRect) -> CGRect { imageToView(CGRect(x: v.minX, y: 1 - v.maxY, width: v.width, height: v.height)) }
    func viewToVision(_ r: CGRect) -> CGRect {
        let n = viewToImage(r)
        return CGRect(x: n.minX, y: 1 - n.maxY, width: n.width, height: n.height)
    }
    func visionPointToView(_ p: CGPoint) -> CGPoint { imageToView(CGRect(x: p.x, y: 1 - p.y, width: 0, height: 0)).origin }
}

// MARK: - Composition logic

enum Composition {
    /// Where the subject SHOULD end up: scaled to a pleasing share of the crop (28–70% of its height)
    /// and centred on the nearest rule-of-thirds power point, kept inside the crop.
    static func target(for subject: CGRect, in crop: CGRect) -> CGRect {
        guard subject.height > 1, crop.height > 1 else { return subject }
        let frac = subject.height / crop.height
        let k = min(max(frac, 0.28), 0.7) / frac
        let w = subject.width * k, h = subject.height * k
        var pts: [CGPoint] = []
        for fx in [CGFloat(1) / 3, CGFloat(2) / 3] { for fy in [CGFloat(1) / 3, CGFloat(2) / 3] {
            pts.append(CGPoint(x: crop.minX + crop.width * fx, y: crop.minY + crop.height * fy)) } }
        let c = CGPoint(x: subject.midX, y: subject.midY)
        let best = pts.min { hypot($0.x - c.x, $0.y - c.y) < hypot($1.x - c.x, $1.y - c.y) } ?? c
        let inset = crop.insetBy(dx: crop.width * 0.03, dy: crop.height * 0.03)
        var r = CGRect(x: best.x - w / 2, y: best.y - h / 2, width: w, height: h)
        r.origin.x = min(max(r.minX, inset.minX), max(inset.minX, inset.maxX - w))
        r.origin.y = min(max(r.minY, inset.minY), max(inset.minY, inset.maxY - h))
        return r
    }
}

// MARK: - View model

final class CameraViewModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {

    enum Status { case unknown, ready, denied, unavailable }

    // UI state
    @Published var status: Status = .unknown
    @Published var zoomPresets: [ZoomPreset] = []
    @Published var zoomDisplay: CGFloat = 1
    @Published var aspect: AspectOption = .r34
    @Published var flash: FlashOption = .auto
    @Published var rawSupported = false
    @Published var rawOn = false
    @Published var isFront = false
    @Published var gridOn = true
    @Published var levelOn = false
    @Published var showManual = false
    @Published var manualOn = false
    @Published var shutterT: Double = 0.5
    @Published var iso: Double = 100
    @Published var isoRange: ClosedRange<Double> = 25...3200
    @Published var ev: Double = 0
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000.0)...(1.0 / 3.0)
    @Published var frameState: FrameState = .idle
    @Published var frameRect: CGRect = .zero
    @Published var targetRect: CGRect = .zero
    @Published var isScanning = false
    @Published var autoMode = false
    @Published var pose: PoseGuide?
    @Published var focusPoint: CGPoint?
    @Published var focusToken = 0
    @Published var isCapturing = false
    @Published var shutterCount = 0
    @Published var lastImage: UIImage?
    @Published var lastMeta = PhotoMeta()
    @Published var showEditor = false
    let live = LiveState()

    var viewSize = CGSize(width: 390, height: 844)

    // Capture plumbing
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "lockon.session")
    private let videoQueue = DispatchQueue(label: "lockon.vision", qos: .userInitiated) // all Vision work
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var position: AVCaptureDevice.Position = .back
    private var configured = false
    private var kvo: [NSKeyValueObservation] = []
    private let motion = CMMotionManager()
    private static let ciContext = CIContext()

    // Buffer size (written on videoQueue, read on main)
    private let sizeLock = NSLock()
    private var _bufferSize = CGSize(width: 1080, height: 1440)
    private var bufferSize: CGSize {
        get { sizeLock.lock(); defer { sizeLock.unlock() }; return _bufferSize }
        set { sizeLock.lock(); _bufferSize = newValue; sizeLock.unlock() }
    }
    var mapper: ViewfinderMapper { ViewfinderMapper(view: viewSize, image: bufferSize) }

    // videoQueue-only state
    private var trackedObs: VNDetectedObjectObservation?
    private var seq = VNSequenceRequestHandler()
    private var autoFrameRequested = false
    private var autoModeQ = false
    private var lostFrames = 0
    private var poseActive = false
    private var frameCount = 0

    // Photo job state
    private var rawData: Data?
    private var processedData: Data?
    private var photoMeta: PhotoMeta?
    private var jobCrop: CGRect = .zero
    private var jobViewSize: CGSize = .zero

    // MARK: Crop rect (the saved-image region, in view coordinates)

    static func cropRect(in size: CGSize, aspect: CGFloat) -> CGRect {
        var w = size.width, h = w / aspect
        if h > size.height { h = size.height; w = h * aspect }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
    var cropRect: CGRect { Self.cropRect(in: viewSize, aspect: aspect.ratio) }

    // MARK: Lifecycle

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: launch()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.launch() } else { DispatchQueue.main.async { self.status = .denied } }
            }
        default: DispatchQueue.main.async { self.status = .denied }
        }
        if levelOn { startMotion() }
    }

    private func launch() {
        sessionQueue.async {
            self.configureSessionIfNeeded()
            if self.configured, !self.session.isRunning { self.session.startRunning() }
            if self.configured {
                DispatchQueue.main.async {
                    self.status = .ready
                }
            }
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
        motion.stopDeviceMotionUpdates()
    }

    private func bestDevice(_ pos: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if pos == .back {
            // Virtual devices expose every physical lens through one zoom range.
            for t in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera] {
                if let d = AVCaptureDevice.default(t, for: .video, position: .back) { return d }
            }
            return nil
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: pos)
    }

    private func configureSessionIfNeeded() {
        guard !configured else { return }
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard let dev = bestDevice(.back), let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = .unavailable }
            return
        }
        session.addInput(input)
        device = dev
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        videoOutput.alwaysDiscardsLateVideoFrames = true            // drop late frames → UI stays smooth
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue) // Vision runs off the main thread
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if photoOutput.isAppleProRAWSupported { photoOutput.isAppleProRAWEnabled = true }
        if let dim = dev.activeFormat.supportedMaxPhotoDimensions.last { photoOutput.maxPhotoDimensions = dim }
        applyConnectionOrientation()
        session.commitConfiguration()
        configured = true
        setupDeviceCapabilities()
    }

    private func applyConnectionOrientation() {
        let outs: [AVCaptureOutput] = [videoOutput, photoOutput]
        for o in outs {
            guard let c = o.connection(with: .video) else { continue }
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 } // upright portrait buffers
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = (position == .front)                        // match the mirrored preview
            }
        }
    }

    private func withDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let d = device else { return }
        do { try d.lockForConfiguration(); body(d); d.unlockForConfiguration() } catch {}
    }

    private func setupDeviceCapabilities() {
        guard let d = device else { return }
        // Zoom presets: factor 1.0 on a virtual device with an ultra-wide IS the ultra-wide (0.5x),
        // so "1x" = the first lens switch-over factor.
        let hasUW = d.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        let hasTele = d.constituentDevices.contains { $0.deviceType == .builtInTelephotoCamera }
        let sw = d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let base: CGFloat = hasUW ? (sw.first ?? 1) : 1
        var displays: [CGFloat] = []
        if hasUW { displays.append(0.5) }
        displays.append(1)
        if d.maxAvailableVideoZoomFactor >= 2 * base { displays.append(2) }
        if hasTele, let t = sw.last { let r = (t / base).rounded(); if r > 2 { displays.append(r) } }
        let presets = displays
            .filter { $0 * base >= d.minAvailableVideoZoomFactor && $0 * base <= d.maxAvailableVideoZoomFactor }
            .map { ZoomPreset(display: $0, factor: $0 * base) }
        withDevice { $0.videoZoomFactor = min(max(base, $0.minAvailableVideoZoomFactor), $0.maxAvailableVideoZoomFactor) }

        let fmt = d.activeFormat
        let raw = !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
        let lo = max(fmt.minExposureDuration.seconds, 1.0 / 8000.0)
        let hi = max(lo * 2, min(fmt.maxExposureDuration.seconds, 1.0 / 3.0))
        let isoLo = Double(fmt.minISO), isoHi = max(Double(fmt.maxISO), Double(fmt.minISO) + 1)
        kvo = [
            d.observe(\.iso, options: [.new]) { [weak self] dev, _ in self?.updateReadout(dev) },
            d.observe(\.exposureDuration, options: [.new]) { [weak self] dev, _ in self?.updateReadout(dev) }
        ]
        DispatchQueue.main.async {
            self.zoomPresets = presets
            self.zoomDisplay = 1
            self.rawSupported = raw
            if !raw { self.rawOn = false }
            self.isoRange = isoLo...isoHi
            self.shutterRange = lo...hi
            self.isFront = (self.position == .front)
        }
    }

    private func updateReadout(_ d: AVCaptureDevice) {
        let isoT = String(format: "%.0f", d.iso)
        let shT = Self.shutterString(d.exposureDuration.seconds)
        DispatchQueue.main.async {
            if self.live.isoText != isoT { self.live.isoText = isoT }
            if self.live.shutterText != shT { self.live.shutterText = shT }
        }
    }

    static func shutterString(_ d: Double) -> String {
        guard d > 0 else { return "—" }
        return d >= 0.5 ? String(format: "%.1f\"", d) : "1/\(Int((1 / d).rounded()))"
    }

    // MARK: Camera controls

    func setZoom(_ p: ZoomPreset) {
        Haptics.impact(.light)
        zoomDisplay = p.display
        sessionQueue.async { self.withDevice { $0.ramp(toVideoZoomFactor: p.factor, withRate: 6) } }
    }

    func cycleFlash() { Haptics.impact(.light); flash = flash.next }
    func cycleAspect() { Haptics.impact(.light); withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { aspect = aspect.next } }
    func toggleRaw() { Haptics.impact(.light); rawOn.toggle() }
    func toggleGrid() { Haptics.impact(.light); gridOn.toggle() }
    func toggleLevel() { Haptics.impact(.light); levelOn.toggle(); if levelOn { startMotion() } else { motion.stopDeviceMotionUpdates() } }

    func flipCamera() {
        Haptics.impact(.medium)
        clearFrame()
        sessionQueue.async {
            let newPos: AVCaptureDevice.Position = self.position == .back ? .front : .back
            guard let nd = self.bestDevice(newPos), let ni = try? AVCaptureDeviceInput(device: nd) else { return }
            self.session.beginConfiguration()
            for i in self.session.inputs { self.session.removeInput(i) }
            if self.session.canAddInput(ni) { self.session.addInput(ni); self.device = nd; self.position = newPos }
            else if let old = try? AVCaptureDeviceInput(device: self.device ?? nd) { self.session.addInput(old) }
            if let dim = self.device?.activeFormat.supportedMaxPhotoDimensions.last { self.photoOutput.maxPhotoDimensions = dim }
            self.applyConnectionOrientation()
            self.session.commitConfiguration()
            self.applyConnectionOrientation()
            self.setupDeviceCapabilities()
            DispatchQueue.main.async { self.manualOn = false }
        }
    }

    // Manual exposure
    func duration(for t: Double) -> Double { shutterRange.lowerBound * pow(shutterRange.upperBound / shutterRange.lowerBound, t) }
    func t(for duration: Double) -> Double {
        let lo = shutterRange.lowerBound, hi = shutterRange.upperBound
        return min(max(log(max(duration, lo) / lo) / log(hi / lo), 0), 1)
    }

    func toggleManual() {
        Haptics.impact(.medium)
        manualOn.toggle()
        if manualOn {
            sessionQueue.async {
                guard let d = self.device else { return }
                let dur = d.exposureDuration.seconds, isoNow = Double(d.iso)
                DispatchQueue.main.async {
                    self.iso = min(max(isoNow, self.isoRange.lowerBound), self.isoRange.upperBound)
                    self.shutterT = self.t(for: dur)
                    self.applyManual()
                }
            }
        } else {
            sessionQueue.async { self.withDevice { $0.exposureMode = .continuousAutoExposure } }
        }
    }

    func applyManual() {
        let dur = duration(for: shutterT), isoVal = Float(iso)
        sessionQueue.async {
            self.withDevice { d in
                let f = d.activeFormat
                let s = min(max(dur, f.minExposureDuration.seconds), f.maxExposureDuration.seconds)
                let i = min(max(isoVal, f.minISO), f.maxISO)
                d.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000), iso: i, completionHandler: nil)
            }
        }
    }

    func applyEV() {
        let v = Float(ev)
        sessionQueue.async { self.withDevice { d in d.setExposureTargetBias(min(max(v, d.minExposureTargetBias), d.maxExposureTargetBias), completionHandler: nil) } }
    }

    // Tap to focus / expose
    func focus(at p: CGPoint) {
        Haptics.impact(.light)
        let n = mapper.viewToImage(CGRect(origin: p, size: .zero)).origin
        let nx = isFront ? 1 - n.x : n.x
        // Device points of interest live in the sensor's native landscape space:
        // for an upright portrait image, (x, y)_device = (y, 1 - x)_image.
        let dp = CGPoint(x: min(max(n.y, 0), 1), y: min(max(1 - nx, 0), 1))
        let manual = manualOn
        sessionQueue.async {
            self.withDevice { d in
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = dp; d.focusMode = .continuousAutoFocus }
                if !manual, d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = dp; d.exposureMode = .continuousAutoExposure }
            }
        }
        focusPoint = p
        focusToken += 1
        let token = focusToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if self.focusToken == token { withAnimation { self.focusPoint = nil } } }
    }

    // MARK: Frame (Auto Frame / Custom Frame / tracking)

    func beginCustomFrame() {
        Haptics.impact(.medium)
        clearFrame()
        let s = viewSize, w = s.width * 0.55
        let r = CGRect(x: (s.width - w) / 2, y: s.height * 0.32, width: w, height: w * 1.25)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.72)) { frameRect = r; frameState = .editing }
    }

    /// Fully automatic mode: find subject → lock → track → guide. Re-scans by itself if tracking is lost.
    func autoFrame() {
        Haptics.impact(.medium)
        if autoMode { cancelFrame(); return }
        clearFrame()
        autoMode = true
        isScanning = true
        videoQueue.async { self.autoModeQ = true; self.lostFrames = 0; self.autoFrameRequested = true }
    }

    /// Stops auto mode and removes any frame.
    func cancelFrame() {
        autoMode = false
        videoQueue.async { self.autoModeQ = false }
        clearFrame()
    }

    /// Called when the finger lifts: start tracking the region with VNTrackObjectRequest.
    func lockFrame(_ rect: CGRect) {
        let r = rect.standardized
        let vr = mapper.viewToVision(r).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard vr.width > 0.02, vr.height > 0.02 else { return }
        Haptics.impact(.heavy)
        frameRect = r
        targetRect = Composition.target(for: r, in: cropRect)
        live.trackedRect = r
        live.guidance = nil
        videoQueue.async {
            self.seq = VNSequenceRequestHandler()
            self.trackedObs = VNDetectedObjectObservation(boundingBox: vr)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { frameState = .locked }
    }

    func clearFrame() {
        videoQueue.async { self.trackedObs = nil; self.autoFrameRequested = false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { frameState = .idle }
        frameRect = .zero; targetRect = .zero
        live.trackedRect = .zero; live.guidance = nil
        isScanning = false
    }

    func selectPose(_ g: PoseGuide?) {
        Haptics.impact(.light)
        withAnimation(.easeInOut(duration: 0.2)) { pose = g }
        live.bodyPoints = []; live.poseFeedback = g == nil ? .idle : .noBody
        videoQueue.async { self.poseActive = (g != nil) }
    }

    // MARK: Video frames → Vision (runs on videoQueue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        if size != bufferSize { bufferSize = size }
        frameCount &+= 1
        if autoFrameRequested { autoFrameRequested = false; runAutoFrame(pb) }
        if trackedObs != nil { runTracking(pb) }
        if poseActive, frameCount % 5 == 0 { runPose(pb) }
    }

    private func runTracking(_ pb: CVPixelBuffer) {
        guard let obs = trackedObs else { return }
        let req = VNTrackObjectRequest(detectedObjectObservation: obs)
        req.trackingLevel = .fast
        do { try seq.perform([req], on: pb, orientation: .up) } catch { return }
        guard let r = req.results?.first as? VNDetectedObjectObservation else { return }
        if r.confidence < 0.25 { // keep last good observation so tracking can re-acquire
            lostFrames += 1
            if autoModeQ, lostFrames > 20 { // auto mode: give up and re-scan the scene
                lostFrames = 0; trackedObs = nil; autoFrameRequested = true
                DispatchQueue.main.async {
                    self.isScanning = true; self.live.guidance = nil
                    withAnimation { self.frameState = .idle }
                }
                return
            }
            DispatchQueue.main.async { if self.frameState == .locked, self.live.guidance != .lost { self.live.guidance = .lost } }
            return
        }
        lostFrames = 0
        trackedObs = r
        let box = r.boundingBox // Vision space (bottom-left origin)
        DispatchQueue.main.async { self.applyTracked(box) }
    }

    private func applyTracked(_ box: CGRect) {
        guard frameState == .locked else { return }
        let new = mapper.visionToView(box)
        let prev = live.trackedRect
        live.trackedRect = prev == .zero ? new : prev.lerp(to: new, 0.55) // light smoothing
        let g = guidance(tracked: live.trackedRect, target: targetRect)
        if g != live.guidance {
            if g == .perfect { Haptics.success() }
            live.guidance = g
        }
    }

    /// Camera-movement cues. Subject right of its target → pan the camera right (subject drifts left).
    private func guidance(tracked: CGRect, target: CGRect) -> Guidance {
        let dx = tracked.midX - target.midX, dy = tracked.midY - target.midY
        let tx = max(14, target.width * 0.12), ty = max(14, target.height * 0.12)
        if abs(dx) > tx { return dx > 0 ? .moveRight : .moveLeft }
        if abs(dy) > ty { return dy > 0 ? .moveDown : .moveUp }
        let ratio = sqrt(tracked.area / max(target.area, 1))
        if ratio > 1.15 { return .zoomOut }
        if ratio < 0.87 { return .zoomIn }
        return .perfect
    }

    private func runAutoFrame(_ pb: CVPixelBuffer) {
        let sal = VNGenerateAttentionBasedSaliencyImageRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let h = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up)
        try? h.perform([sal, faceReq])

        var subject: CGRect?
        let faces = (faceReq.results as? [VNFaceObservation]) ?? []
        if let f = faces.max(by: { $0.boundingBox.area < $1.boundingBox.area }) {
            // Faces win: head-and-shoulders box (Vision y grows upward, so extend DOWN by lowering y).
            let b = f.boundingBox
            subject = CGRect(x: b.minX - b.width * 0.6, y: b.minY - b.height * 1.5, width: b.width * 2.2, height: b.height * 2.8)
        } else if let objs = (sal.results as? [VNSaliencyImageObservation])?.first?.salientObjects, !objs.isEmpty {
            let best = objs.max { Float($0.boundingBox.area) * $0.confidence < Float($1.boundingBox.area) * $1.confidence }!
            let b = best.boundingBox
            subject = b.insetBy(dx: -b.width * 0.12, dy: -b.height * 0.12)
        }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let s = (subject ?? CGRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)).intersection(unit)
        DispatchQueue.main.async {
            self.isScanning = false
            let vr = self.mapper.visionToView(s)
            if self.autoMode {
                self.lockFrame(vr) // automatic: no manual sizing step
            } else {
                Haptics.impact(.medium)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { self.frameRect = vr; self.frameState = .editing }
            }
        }
    }

    private func runPose(_ pb: CVPixelBuffer) {
        let req = VNDetectHumanBodyPoseRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up).perform([req])
        var pts: [CGPoint] = []
        if let obs = req.results?.first, let all = try? obs.recognizedPoints(.all) {
            pts = all.values.filter { $0.confidence > 0.3 }.map { $0.location } // Vision space
        }
        DispatchQueue.main.async {
            guard let g = self.pose else { return }
            let m = self.mapper
            let vp = pts.map { m.visionPointToView($0) }
            self.live.bodyPoints = vp
            self.live.poseFeedback = Self.poseFeedback(points: vp, guide: g, view: self.viewSize)
        }
    }

    private static func poseFeedback(points: [CGPoint], guide: PoseGuide, view: CGSize) -> PoseFeedback {
        guard points.count >= 4 else { return .noBody }
        let xs = points.map(\.x), ys = points.map(\.y)
        let body = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let t = guide.rect(in: view)
        let dx = body.midX - t.midX
        if abs(dx) > view.width * 0.08 { return dx > 0 ? .panRight : .panLeft }
        let ratio = body.height / max(t.height, 1)
        if ratio > 1.2 { return .stepBack }
        if ratio < 0.8 { return .moveCloser }
        return .aligned
    }

    // MARK: Spirit level

    private func startMotion() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let g = m?.gravity, let self else { return }
            let angle = atan2(g.x, -g.y) * 180 / .pi // 0° when the phone is upright; + = clockwise tilt
            let flat = abs(g.z) > 0.92
            if abs(angle - self.live.levelAngle) > 0.15 { self.live.levelAngle = angle }
            if self.live.levelVisible == flat { self.live.levelVisible = !flat }
        }
    }

    // MARK: Photo capture

    func capturePhoto() {
        guard !isCapturing, status == .ready else { return }
        isCapturing = true
        shutterCount += 1
        jobCrop = cropRect; jobViewSize = viewSize
        let fm = flash.avMode, wantsRaw = rawOn && rawSupported
        sessionQueue.async {
            self.rawData = nil; self.processedData = nil; self.photoMeta = nil
            self.photoOutput.capturePhoto(with: self.makeSettings(raw: wantsRaw, flash: fm), delegate: self)
        }
    }

    private func makeSettings(raw: Bool, flash: AVCaptureDevice.FlashMode) -> AVCapturePhotoSettings {
        let codec: AVVideoCodecType = photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
        if raw {
            let fmts = photoOutput.availableRawPhotoPixelFormatTypes
            let fmt = fmts.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
                ?? fmts.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })
            if let fmt { return AVCapturePhotoSettings(rawPixelFormatType: fmt, processedFormat: [AVVideoCodecKey: codec]) }
        }
        let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
        if photoOutput.supportedFlashModes.contains(flash) { s.flashMode = flash }
        if let dim = device?.activeFormat.supportedMaxPhotoDimensions.last { s.maxPhotoDimensions = dim }
        return s
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        if photo.isRawPhoto { rawData = data }
        else { processedData = data; photoMeta = PhotoMeta(metadata: photo.metadata) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let raw = rawData, proc = processedData, meta = photoMeta ?? PhotoMeta()
        guard let proc, let img = cropUpright(data: proc, viewRect: jobCrop, viewSize: jobViewSize) else {
            DispatchQueue.main.async { self.isCapturing = false }
            return
        }
        if let raw { saveRAWPair(raw: raw, processed: proc) }
        DispatchQueue.main.async {
            self.lastImage = img; self.lastMeta = meta
            self.isCapturing = false
            self.showEditor = true
        }
    }

    /// Crop the captured photo to exactly what the aspect mask showed (same aspect-fill math as the preview).
    private func cropUpright(data: Data, viewRect: CGRect, viewSize: CGSize) -> UIImage? {
        guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let e = ci.extent
        let n = ViewfinderMapper(view: viewSize, image: e.size).viewToImage(viewRect).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard n.width > 0, n.height > 0 else { return nil }
        // CoreImage has a bottom-left origin → flip y once more here.
        let r = CGRect(x: e.minX + n.minX * e.width, y: e.minY + (1 - n.maxY) * e.height,
                       width: n.width * e.width, height: n.height * e.height).integral
        let out = ci.cropped(to: r)
        guard let cg = Self.ciContext.createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func saveRAWPair(raw: Data, processed: Data) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { st in
            guard st == .authorized || st == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                let o = PHAssetResourceCreationOptions()
                o.uniformTypeIdentifier = AVFileType.dng.rawValue
                req.addResource(with: .photo, data: raw, options: o)
                req.addResource(with: .alternatePhoto, data: processed, options: nil)
            }, completionHandler: nil)
        }
    }

    func openLast() { if lastImage != nil { Haptics.impact(.light); showEditor = true } }
}
