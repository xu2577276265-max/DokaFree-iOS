import AVFoundation
import CoreImage
import MetalKit
import Photos
import SwiftUI
import UIKit

struct CapturedPhoto: Identifiable {
    let id: String
    let createdAt: Date
    let originalImage: UIImage
    var finalImage: UIImage
    var filterId: String
    let photographerId: String
    let sceneLabel: String
    let score: Int
    var isImported = false
    var exposureEV = 0.0
    var autoRetouch = true
    var finish: PortraitFinish = .classic
    var crop: PortraitCrop?

    func source(for selection: PortraitCrop?) -> UIImage? {
        guard let selection else { return originalImage }
        guard let cg = originalImage.cgImage,
              CGRect(x: 0, y: 0, width: cg.width, height: cg.height).contains(selection.pixels),
              let slice = cg.cropping(to: selection.pixels) else { return nil }
        return UIImage(cgImage: slice, scale: originalImage.scale, orientation: .up)
    }

    var estimatedBytes: Int {
        func bytes(_ image: UIImage) -> Int {
            guard let cg = image.cgImage else { return 0 }
            return cg.bytesPerRow * cg.height
        }
        return bytes(originalImage) + (originalImage === finalImage ? 0 : bytes(finalImage))
    }
}

final class CameraManager: NSObject, ObservableObject {
    // UI properties and user actions are confined to the main thread.
    @Published private(set) var isAuthorized = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var isReady = false
    @Published private(set) var isProcessing = false
    @Published private(set) var isSaving = false
    @Published private(set) var cameraError: String?
    @Published private(set) var availableZoomSteps: [Double] = []
    @Published var selectedFilterId = "doka_portrait" {
        didSet {
            if (selectedFilterId == "natural" || FilmPreset.byId(selectedFilterId).params.mono)
                && portraitFinish.style != .classic { portraitFinish = .classic }
            updatePreview()
        }
    }
    @Published private(set) var portraitFinish: PortraitFinish = .classic {
        didSet { updatePreview() }
    }
    var effectiveFinish: PortraitFinish {
        selectedPhotographerId == "romy" ? portraitFinish.applicable(to: selectedFilterId) : .classic
    }

    func choosePortraitStyle(_ style: PortraitStyle) {
        guard selectedPhotographerId == "romy" else { return }
        if style != .classic && (selectedFilterId == "natural" || FilmPreset.byId(selectedFilterId).params.mono) {
            selectedFilterId = "doka_portrait"
        }
        portraitFinish = PortraitFinish(style: style, strength: portraitFinish.strength)
        showToast(style.caption)
    }

    func setPortraitStrength(_ amount: Double) {
        guard amount.isFinite else { return }
        portraitFinish.strength = min(1.0, max(0, amount))
    }
    @Published var selectedPhotographerId = "romy" {
        didSet { resetComposition(); updatePreview() }
    }
    @Published var aspectRatio: AspectRatioMode = .threeFour {
        didSet { resetComposition(); updatePreview() }
    }
    @Published var zoomDisplayFactor = 1.0
    @Published var exposureEV = 0.0 { didSet { updatePreview() } }
    @Published var portraitPlacement: PortraitPlacement = .automatic {
        didSet { refreshPortrait() }
    }
    private var pinAnchor: CGRect?
    var hasPortraitPin: Bool { pinAnchor != nil }
    @Published var portraitFraming: PortraitFraming = .half {
        didSet {
            UserDefaults.standard.set(portraitFraming.rawValue, forKey: "doka_portrait_framing")
            refreshPortrait()
        }
    }
    @Published var showAR = true {
        didSet {
            resetComposition()
            updatePreview()
            if isReady && showAR {
                analyzer.startMotionUpdates()
                analyzer.resetTracking(placement: portraitPlacement)
            } else {
                analyzer.stopMotionUpdates()
            }
            #if DEBUG && targetEnvironment(simulator)
            if showAR && sampleInput != nil { analyzePortraitSample() }
            #endif
        }
    }
    @Published var showGrid = true
    @Published var autoRetouch = true
    @Published var autoPortraitZoom = true {
        didSet { zoomPlan = PortraitZoom() }
    }
    @Published var spokenGuidance = false {
        didSet { stopSpeaking() }
    }
    @Published var enableHaptics = true
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published private(set) var availableFlashModes: [AVCaptureDevice.FlashMode] = []
    @Published var composition: CompositionState = .initial
    @Published var shutterFlash = false
    @Published var toastMessage: String?
    @Published var album: [CapturedPhoto] = []

    let pipeline = FilmPipeline()
    private let analyzer = VisionAnalyzer()
    private let imageQueue = DispatchQueue(label: "com.dokafree.camera.images", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.dokafree.video.frames", qos: .userInteractive)
    private let sessionQueue = DispatchQueue(label: "com.dokafree.camera.session", qos: .userInitiated)

    // Only sessionQueue configures hardware and accesses pendingCapture.
    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var activeDevice: AVCaptureDevice?
    private var wideReferenceZoom: CGFloat = 1
    private var pendingCapture: (id: Int64, recipe: Recipe, data: Data?)?

    private var wantsRunning = false
    private var requestingAccess = false
    private var generation = 0
    private var wasLocked = false
    private var lastHaptic = -Double.infinity
    private var stability = PortraitStability()
    private var zoomPlan = PortraitZoom()
    private var zoomSettlesAt = 0.0
    private var frontCamera = false
    private var voicePlan = PortraitVoice()
    private var speaker: AVSpeechSynthesizer?
    private let lockHaptic = UIImpactFeedbackGenerator(style: .light)
    private let shutterHaptic = UIImpactFeedbackGenerator(style: .medium)
    private var toastID = UUID()

    #if DEBUG && targetEnvironment(simulator)
    // Re-play a short burst from a frozen, ungraded bitmap. The simulator has
    // no capture connection to deliver a subsequent frame when framing changes.
    @Published private(set) var sampleFrame: UIImage?
    private var sampleInput: CGImage?
    private var sampleGeneration = 0
    private var sampleObservations = 0

    func showPortraitSample(_ original: UIImage, framing: PortraitFraming) {
        sampleInput = nil
        portraitFraming = framing
        // Decode once, independent of UIImage's discardable JPEG backing.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let decoded = UIGraphicsImageRenderer(size: original.size, format: format).image { _ in
            original.draw(at: .zero)
        }
        guard let bitmap = decoded.cgImage else { return }
        sampleInput = bitmap
        let cropped = pipeline.cropToAspect(CIImage(cgImage: bitmap), ratio: aspectRatio)
        let params = FilmPreset.byId(selectedFilterId).params
        sampleFrame = pipeline.renderUIImage(pipeline.apply(to: cropped, params: params, includeGrain: false))
        analyzePortraitSample()
    }

    private func analyzePortraitSample() {
        sampleGeneration += 1
        sampleObservations = 0
        analyzer.startMotionUpdates()
        analyzer.resetTracking(pin: pinAnchor, placement: portraitPlacement)
        deliverSampleFrame(generation: sampleGeneration)
    }

    private func deliverSampleFrame(generation: Int) {
        guard generation == sampleGeneration, let sampleInput, sampleObservations < 3 else { return }
        let frame = pipeline.cropToAspect(CIImage(cgImage: sampleInput), ratio: aspectRatio)
        analyzer.analyzeIfReady(ciImage: frame, photographerId: "romy", framing: portraitFraming) {
            [weak self] observation in
            guard let self, generation == self.sampleGeneration else { return }
            self.sampleObservations += 1
            let state = self.stability.update(observation, at: ProcessInfo.processInfo.systemUptime)
            // Always publish the last measurement, including when no person
            // was found. Never use a prior mode's face or wait for a hit.
            if self.sampleObservations == 3 { self.composition = state }
        }
        // Like captureOutput, keep supplying pixels while Vision is busy.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.deliverSampleFrame(generation: generation)
        }
    }
    #endif

    // Snapshot at shutter time, before the capture delegate or the render queue runs.
    private struct Recipe {
        let date: Date
        let filterId: String
        let photographerId: String
        let ratio: AspectRatioMode?
        let exposureEV: Double
        let autoRetouch: Bool
        let sceneLabel: String
        let score: Int
        let finish: PortraitFinish
    }

    private struct Preview: Equatable {
        let generation: Int
        let frontCamera: Bool
        let ratio: AspectRatioMode
        let filterId: String
        let photographerId: String
        let exposureEV: Double
        let showAR: Bool
        let framing: PortraitFraming
        let finish: PortraitFinish
    }

    // Shared with the video output and MTKView. Never render under this lock.
    private let frameLock = NSLock()
    private var preview: Preview?
    private var sourceAspect: CGFloat = 0.75
    private var frame: CIImage?
    var latestCIImage: CIImage? {
        frameLock.lock()
        defer { frameLock.unlock() }
        return frame
    }

    private func updatePreview() {
        let options = isReady ? Preview(generation: generation, frontCamera: frontCamera, ratio: aspectRatio,
                                        filterId: selectedFilterId, photographerId: selectedPhotographerId,
                                        exposureEV: exposureEV, showAR: showAR,
                                        framing: portraitFraming, finish: effectiveFinish) : nil
        frameLock.lock()
        preview = options
        if options == nil { frame = nil }
        frameLock.unlock()
        #if DEBUG && targetEnvironment(simulator)
        if let sampleInput, sampleFrame != nil {
            let cropped = pipeline.cropToAspect(CIImage(cgImage: sampleInput), ratio: aspectRatio)
            let params = CompositionSolver.merge(base: FilmPreset.byId(selectedFilterId).params,
                                                  extraEV: exposureEV, retouch: nil)
            let film = selectedFilterId == "natural" ? cropped : pipeline.apply(to: cropped, params: params, includeGrain: false)
            sampleFrame = pipeline.renderUIImage(pipeline.applyFinish(effectiveFinish, to: film))
        }
        #endif
    }

    private func refreshPortrait() {
        resetComposition(pin: pinAnchor)
        updatePreview()
        #if DEBUG && targetEnvironment(simulator)
        if showAR && sampleInput != nil { analyzePortraitSample() }
        #endif
    }

    func pinPortrait(at point: CGPoint) {
        guard showAR, selectedPhotographerId == "romy", !isProcessing else { return }
        guard let face = PortraitPin.touched(point, in: composition.detectedFaces) else {
            showToast("请长按画面中清晰的人脸")
            return
        }
        pinAnchor = face
        refreshPortrait()
        focus(at: CGPoint(x: face.midY, y: 1 - face.midX))
        if enableHaptics { lockHaptic.impactOccurred() }
        showToast("已选中主角 · 点「取消」恢复合影")
    }

    func clearPortraitPin() {
        pinAnchor = nil
        refreshPortrait()
    }

    private func resetComposition(pin: CGRect? = nil, delay: Double = 0) {
        pinAnchor = pin
        zoomPlan = PortraitZoom()
        stopSpeaking()
        wasLocked = false
        stability = PortraitStability()
        if isReady { analyzer.resetTracking(pin: pin, placement: portraitPlacement, delay: delay) }
        composition = .initial
    }

    override init() {
        super.init()
        let d = UserDefaults.standard
        if let saved = d.string(forKey: "doka_portrait_framing"),
           let framing = PortraitFraming(rawValue: saved) { portraitFraming = framing }
        autoRetouch = d.object(forKey: "doka_auto_retouch") as? Bool ?? true
        autoPortraitZoom = d.object(forKey: "doka_auto_zoom") as? Bool ?? true
        spokenGuidance = d.bool(forKey: "doka_voice")
        showGrid = d.object(forKey: "doka_grid") as? Bool ?? true
        enableHaptics = d.object(forKey: "doka_haptics") as? Bool ?? true
        lockHaptic.prepare()
        shutterHaptic.prepare()
        for name in [AVCaptureSession.wasInterruptedNotification,
                     AVCaptureSession.interruptionEndedNotification,
                     AVCaptureSession.runtimeErrorNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged(_:)),
                                                   name: name, object: session)
        }
    }

    func savePrefs() {
        let d = UserDefaults.standard
        d.set(autoRetouch, forKey: "doka_auto_retouch")
        d.set(autoPortraitZoom, forKey: "doka_auto_zoom")
        d.set(spokenGuidance, forKey: "doka_voice")
        d.set(showGrid, forKey: "doka_grid")
        d.set(enableHaptics, forKey: "doka_haptics")
    }

    func start() {
        wantsRunning = true
        #if targetEnvironment(simulator)
        if AVCaptureDevice.default(for: .video) == nil {
            stopSession()
            cameraError = "模拟器没有实体镜头，可导入照片"
            return
        }
        #endif
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        isAuthorized = status == .authorized
        permissionDenied = status == .denied || status == .restricted
        if isAuthorized {
            if !isReady { configureAndRun() }
            return
        }
        // Invalidate a start request even if it has not yet published readiness.
        stopSession()
        cameraError = permissionDenied ? "请在系统设置中允许访问相机" : nil
        guard status == .notDetermined, !requestingAccess else { return }
        requestingAccess = true
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.requestingAccess = false
                if self.wantsRunning { self.start() }
            }
        }
    }

    func stop() {
        wantsRunning = false
        stopSession()
    }

    private func stopSession() {
        invalidatePreview()
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func invalidatePreview() {
        generation += 1
        #if DEBUG && targetEnvironment(simulator)
        sampleGeneration += 1
        #endif
        isReady = false
        availableZoomSteps = []
        availableFlashModes = []
        flashMode = .off
        updatePreview()
        resetComposition()
        analyzer.stopMotionUpdates()
    }

    @objc private func sessionChanged(_ notification: Notification) {
        let name = notification.name
        let reset = (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
        if name == AVCaptureSession.runtimeErrorNotification {
            sessionQueue.async { [weak self] in
                guard let self, self.pendingCapture != nil else { return }
                self.pendingCapture = nil
                self.failProcessing("拍照被中断，请重试")
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsRunning else { return }
            if name == AVCaptureSession.interruptionEndedNotification || (reset && self.isReady) {
                self.invalidatePreview()
                self.start()
            } else {
                self.invalidatePreview()
                self.cameraError = name == AVCaptureSession.wasInterruptedNotification
                    ? "相机暂时被占用，可先导入照片" : "相机启动失败，请重试或导入照片"
            }
        }
    }

    private func configureAndRun(switchLens: Bool = false) {
        invalidatePreview()
        cameraError = nil
        let token = generation
        let previousZoom = zoomDisplayFactor
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let previous = self.activeDevice?.position ?? .back
            let desired: AVCaptureDevice.Position = switchLens ? (previous == .back ? .front : .back) : previous
            let changed = self.configureSession(position: desired)
            guard let device = self.activeDevice, device.isConnected else {
                DispatchQueue.main.async {
                    guard token == self.generation else { return }
                    self.cameraError = "没有可用的相机，可导入照片进行分析"
                }
                return
            }
            let isFront = device.position == .front
            let steps = [0.5, 1.0, 1.5, 2.0, 2.5, 3.0].filter { step in
                let factor = CGFloat(step) * self.wideReferenceZoom
                return factor >= device.minAvailableVideoZoomFactor && factor <= device.maxAvailableVideoZoomFactor
            }
            _ = self.setZoom(switchLens && changed ? 1 : previousZoom, on: device, animated: false)
            let actual = Double(device.videoZoomFactor / self.wideReferenceZoom)
            if !self.session.isRunning { self.session.startRunning() }
            let flashes: [AVCaptureDevice.FlashMode] = [.off, .auto, .on].filter {
                self.photoOutput.supportedFlashModes.contains($0)
            }
            let ready = self.session.isRunning && !self.session.isInterrupted &&
                self.photoOutput.connection(with: .video)?.isActive == true &&
                self.videoOutput.connection(with: .video)?.isActive == true
            DispatchQueue.main.async {
                guard self.wantsRunning, token == self.generation else { return }
                guard ready else {
                    self.cameraError = "相机暂不可用，请重试或导入照片"
                    return
                }
                self.availableZoomSteps = steps
                self.availableFlashModes = flashes
                self.frontCamera = isFront
                self.zoomDisplayFactor = actual
                self.isReady = true
                self.updatePreview()
                if self.showAR {
                    self.analyzer.startMotionUpdates()
                    self.analyzer.resetTracking(placement: self.portraitPlacement)
                }
                if !changed && switchLens { self.showToast("无法切换镜头，已保留当前镜头") }
            }
        }
    }

    private func bestDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera]
        for type in types {
            if let camera = AVCaptureDevice.default(type, for: .video, position: position) { return camera }
        }
        return nil
    }

    // Prepare the new input before disturbing the working lens. Restore it on failure.
    private func configureSession(position: AVCaptureDevice.Position) -> Bool {
        if let device = activeDevice, device.position == position, device.isConnected { return true }
        guard let device = bestDevice(for: position),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let previous = session.inputs.first as? AVCaptureDeviceInput
        session.beginConfiguration()
        defer {
            for output in [videoOutput as AVCaptureOutput, photoOutput] {
                guard let connection = output.connection(with: .video) else { continue }
                if connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = activeDevice?.position == .front
                }
            }
            session.commitConfiguration()
        }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        if let previous { session.removeInput(previous) }
        guard session.canAddInput(input) else {
            if let previous, session.canAddInput(previous) {
                session.addInput(previous)
            } else {
                activeDevice = nil
            }
            return false
        }
        session.addInput(input)

        if session.outputs.isEmpty {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        }
        guard videoOutput.connection(with: .video) != nil, photoOutput.connection(with: .video) != nil else {
            session.removeInput(input)
            if let previous, session.canAddInput(previous) {
                session.addInput(previous)
            } else {
                for output in session.outputs { session.removeOutput(output) }
                activeDevice = nil
            }
            return false
        }
        activeDevice = device
        if device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera,
           let factor = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            wideReferenceZoom = CGFloat(truncating: factor)
        } else {
            wideReferenceZoom = 1
        }
        return true
    }

    func flipCamera() {
        guard isReady, !isProcessing else { return }
        configureAndRun(switchLens: true)
    }

    private func configure(_ device: AVCaptureDevice, changes: () -> Void) -> Bool {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            changes()
            return true
        } catch {
            showToast("暂时无法调整镜头")
            return false
        }
    }

    private func setZoom(_ factor: Double, on device: AVCaptureDevice, animated: Bool) -> Bool {
        configure(device) {
            let target = min(device.maxAvailableVideoZoomFactor,
                             max(device.minAvailableVideoZoomFactor, CGFloat(factor) * wideReferenceZoom))
            if animated {
                device.ramp(toVideoZoomFactor: target, withRate: 8)
            } else {
                device.videoZoomFactor = target
            }
        }
    }

    func applyZoom(_ displayFactor: Double, automatic: Bool = false) {
        guard isReady, !isProcessing, availableZoomSteps.contains(displayFactor) else { return }
        let before = pinAnchor
        let projected = before.flatMap {
            PortraitPin(box: $0).projected(from: zoomDisplayFactor, to: displayFactor)
        }
        if before != nil && projected == nil {
            showToast("主角会出框，请先移到画面中间")
            return
        }
        if !automatic && showAR && selectedPhotographerId == "romy" && autoPortraitZoom {
            autoPortraitZoom = false
            savePrefs()
            showToast("手动变焦 · 点倍率旁的「手动」恢复自动")
        }
        zoomSettlesAt = ProcessInfo.processInfo.systemUptime + 0.85
        resetComposition(pin: projected, delay: 0.85)
        let token = generation
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let changed = self.setZoom(displayFactor, on: device, animated: true)
            DispatchQueue.main.async {
                guard token == self.generation else { return }
                if changed {
                    self.zoomDisplayFactor = displayFactor
                } else if self.pinAnchor == projected {
                    self.resetComposition(pin: before)
                }
            }
        }
    }

    private func stopSpeaking() {
        voicePlan = PortraitVoice()
        speaker?.stopSpeaking(at: .immediate)
    }

    private func guideByVoice(_ state: CompositionState, at now: TimeInterval) {
        guard spokenGuidance, !isProcessing else { return }
        if speaker == nil { speaker = AVSpeechSynthesizer() }
        guard let speaker, !speaker.isSpeaking,
              let cue = voicePlan.prompt(state, at: now),
              let voice = AVSpeechSynthesisVoice(language: "zh-CN") else { return }
        let speech = AVSpeechUtterance(string: cue)
        speech.voice = voice
        speaker.speak(speech)
    }

    func focus(at normalizedPoint: CGPoint) {
        guard isReady, !isProcessing else { return }
        frameLock.lock()
        let fullAspect = sourceAspect
        frameLock.unlock()
        let target = CGFloat(aspectRatio.widthOverHeight)
        // The view already rotated the point to sensor coordinates. Undo the
        // centered preview crop and the front camera's horizontal mirroring.
        let x = 0.5 + (normalizedPoint.x - 0.5) * min(1, fullAspect / target)
        let y = 0.5 + (normalizedPoint.y - 0.5) * min(1, target / fullAspect)
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let point = CGPoint(x: x, y: device.position == .front ? 1 - y : y)
            _ = self.configure(device) {
                if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
            }
        }
    }

    func selectPhotographer(_ id: String) {
        let photographer = AIPhotographer.byId(id)
        selectedPhotographerId = photographer.id
        selectedFilterId = photographer.defaultFilterId
        showToast("已切换 AI 摄影师 \(photographer.name)（\(photographer.role)）")
    }

    func capturePhoto() {
        guard isReady, !isProcessing, !isSaving else { return }
        stopSpeaking()
        toastMessage = nil
        isProcessing = true
        let hasSubject = composition.hasSubject
        let recipe = Recipe(date: Date(), filterId: selectedFilterId, photographerId: selectedPhotographerId,
                            ratio: aspectRatio, exposureEV: exposureEV, autoRetouch: autoRetouch,
                            sceneLabel: hasSubject ? composition.scene.rawValue : "未检测到主体",
                            score: hasSubject ? composition.score : 0, finish: effectiveFinish)
        let flash = flashMode
        if enableHaptics { shutterHaptic.impactOccurred() }
        withAnimation(.easeOut(duration: 0.14)) { shutterFlash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeOut(duration: 0.18)) { self.shutterFlash = false }
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.session.isRunning, !self.session.isInterrupted,
                  self.photoOutput.connection(with: .video)?.isActive == true else {
                self.failProcessing("相机未就绪，请重试")
                return
            }
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(flash) { settings.flashMode = flash }
            self.pendingCapture = (settings.uniqueID, recipe, nil)
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func processImportedImage(_ uiImage: UIImage) {
        guard !isProcessing else {
            showToast("正在处理上一张照片，请稍后再导入")
            return
        }
        isProcessing = true
        let recipe = Recipe(date: Date(), filterId: "natural", photographerId: selectedPhotographerId,
                            ratio: nil, exposureEV: 0, autoRetouch: autoRetouch,
                            sceneLabel: "导入照片", score: 0, finish: .classic)
        processPhoto(recipe) { pipeline in pipeline.uprightOriginal(uiImage) }
    }

    private func processPhoto(_ recipe: Recipe, original: @escaping (FilmPipeline) -> UIImage?) {
        imageQueue.async { [weak self] in
            guard let self else { return }
            autoreleasepool {
                guard let source = original(self.pipeline),
                      let final = self.pipeline.grade(source, filterId: recipe.filterId,
                                                      photographerId: recipe.photographerId,
                                                      exposureEV: recipe.exposureEV,
                                                      autoRetouch: recipe.autoRetouch,
                                                      portraitMetering: recipe.ratio != nil && recipe.photographerId == "romy",
                                                      finish: recipe.finish) else {
                    self.failProcessing("无法处理照片，请重试")
                    return
                }
                let item = CapturedPhoto(
                    id: UUID().uuidString, createdAt: recipe.date, originalImage: source, finalImage: final,
                    filterId: recipe.filterId, photographerId: recipe.photographerId,
                    sceneLabel: recipe.sceneLabel, score: recipe.score, isImported: recipe.ratio == nil,
                    exposureEV: recipe.exposureEV, autoRetouch: recipe.autoRetouch, finish: recipe.finish
                )
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.album.insert(item, at: 0)
                    self.trimAlbum(keeping: item.id)
                    if !item.isImported { self.saveToPhotosLibrary(item.finalImage) }
                }
            }
        }
    }

    func stylePrints(_ photo: CapturedPhoto, film: String, strength: Double) async -> [PortraitStyle: UIImage] {
        await withCheckedContinuation { response in
            imageQueue.async { [pipeline] in
                let prints = autoreleasepool {
                    pipeline.styleThumbnails(for: photo, filterId: film, strength: strength)
                }
                response.resume(returning: prints)
            }
        }
    }

    func framingOptions(for photo: CapturedPhoto) async -> [PortraitCrop] {
        await withCheckedContinuation { response in
            imageQueue.async { [pipeline] in
                let choices = autoreleasepool { pipeline.portraitFrames(photo.originalImage) }
                response.resume(returning: choices)
            }
        }
    }

    enum FramingChange { case keep, replace(PortraitCrop?) }

    func regradePhoto(id: String, newFilterId: String, finish newFinish: PortraitFinish? = nil,
                      framing: FramingChange = .keep) {
        guard !isProcessing, let photo = album.first(where: { $0.id == id }) else { return }
        let finish = (newFinish ?? photo.finish).applicable(to: newFilterId)
        let crop: PortraitCrop?
        switch framing {
        case .keep: crop = photo.crop
        case .replace(let replacement): crop = replacement
        }
        guard photo.filterId != newFilterId || photo.finish != finish || photo.crop != crop else { return }
        isProcessing = true
        imageQueue.async { [weak self] in
            guard let self else { return }
            let result: UIImage? = autoreleasepool {
                guard let source = photo.source(for: crop) else { return nil }
                return self.pipeline.grade(source, filterId: newFilterId,
                                    photographerId: photo.photographerId, exposureEV: photo.exposureEV,
                                    autoRetouch: photo.autoRetouch,
                                    portraitMetering: !photo.isImported && photo.photographerId == "romy",
                                    finish: finish)
            }
            DispatchQueue.main.async {
                defer { self.isProcessing = false }
                guard let index = self.album.firstIndex(where: { $0.id == id }) else { return }
                guard let result else { self.showToast("调色失败，已保留原效果"); return }
                var changed = photo
                changed.filterId = newFilterId
                changed.finish = finish
                changed.crop = crop
                changed.finalImage = result
                self.album[index] = changed
                self.trimAlbum(keeping: id)
            }
        }
    }

    // The workspace is transient. Bound full-resolution images by estimated
    // decoded size as well as count; never evict the picture being edited.
    private func trimAlbum(keeping id: String) {
        var bytes = album.reduce(0) { $0 + $1.estimatedBytes }
        while (album.count > 6 || bytes > 180 * 1024 * 1024),
              let index = album.lastIndex(where: { $0.id != id }) {
            bytes -= album.remove(at: index).estimatedBytes
        }
    }

    private func failProcessing(_ message: String) {
        DispatchQueue.main.async {
            self.isProcessing = false
            self.showToast(message)
        }
    }

    func saveToPhotosLibrary(_ image: UIImage) {
        guard !isSaving, !isProcessing else { return }
        toastMessage = nil
        isSaving = true
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.finishSaving("未保存，请在系统设置中允许添加照片")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                self.finishSaving(success ? "已保存到系统相册" : "保存失败，请检查相册权限和可用空间后重试")
            }
        }
    }

    private func finishSaving(_ message: String) {
        DispatchQueue.main.async {
            self.isSaving = false
            self.showToast(message)
        }
    }

    func showToast(_ message: String) {
        DispatchQueue.main.async {
            let id = UUID()
            self.toastID = id
            self.toastMessage = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                if self.toastID == id { self.toastMessage = nil }
            }
        }
    }
}

// MARK: - Live Video Stream Delegate
extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        frameLock.lock()
        let options = preview
        frameLock.unlock()
        guard let options, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let raw = CIImage(cvPixelBuffer: buffer)
        let cropped = pipeline.cropToAspect(raw, ratio: options.ratio)
        let image: CIImage
        if options.filterId == "natural" {
            image = cropped
        } else {
            let base = FilmPreset.byId(options.filterId).params
            let params = CompositionSolver.merge(base: base, extraEV: options.exposureEV, retouch: nil)
            let film = pipeline.apply(to: cropped, params: params, includeGrain: false)
            image = pipeline.applyFinish(options.finish, to: film)
        }

        frameLock.lock()
        let current = preview == options
        if current {
            frame = image
            sourceAspect = raw.extent.width / raw.extent.height
        }
        frameLock.unlock()
        guard current, options.showAR else { return }

        analyzer.analyzeIfReady(ciImage: cropped, photographerId: options.photographerId,
                                framing: options.framing, frontCamera: options.frontCamera) { [weak self] observation in
            guard let self, self.isReady, self.showAR, self.generation == options.generation,
                  self.portraitFraming == options.framing,
                  self.selectedPhotographerId == options.photographerId, self.aspectRatio == options.ratio else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= self.zoomSettlesAt else { return }
            if let box = observation.pinnedFace, self.pinAnchor != nil { self.pinAnchor = box }
            if options.photographerId == "romy", self.autoPortraitZoom,
               !self.isProcessing, !self.isSaving,
               let step = self.zoomPlan.next(observation, framing: options.framing,
                                             current: self.zoomDisplayFactor,
                                             steps: self.availableZoomSteps, at: now) {
                self.applyZoom(step, automatic: true)
                return
            }
            let state = options.photographerId == "romy"
                ? self.stability.update(observation, at: now) : observation
            if options.photographerId == "romy" { self.guideByVoice(state, at: now) }
            if state.locked && !self.wasLocked && self.enableHaptics && now - self.lastHaptic > 1 {
                self.lockHaptic.impactOccurred()
                self.lastHaptic = now
            }
            self.wasLocked = state.locked
            self.composition = state
        }
    }
}

// MARK: - Full-resolution stills
extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let data = error == nil ? photo.fileDataRepresentation() : nil
        sessionQueue.async { [weak self] in
            guard let self, self.pendingCapture?.id == id else { return }
            self.pendingCapture?.data = data
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        let id = resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self, let shot = self.pendingCapture, shot.id == id else { return }
            self.pendingCapture = nil
            guard error == nil, let data = shot.data, let ratio = shot.recipe.ratio else {
                self.failProcessing("拍照失败，请重试")
                return
            }
            self.processPhoto(shot.recipe) { pipeline in
                // The photo connection already encoded orientation and front-camera mirroring.
                guard let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
                return pipeline.renderUIImage(pipeline.cropToAspect(source, ratio: ratio))
            }
        }
    }
}

// MARK: - Metal viewfinder
struct MetalPreviewView: UIViewRepresentable {
    @ObservedObject var camera: CameraManager

    func makeCoordinator() -> Coordinator { Coordinator(camera: camera) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = camera.pipeline.device
        view.framebufferOnly = false
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator: NSObject, MTKViewDelegate {
        let camera: CameraManager
        let commandQueue: MTLCommandQueue?
        private weak var lastFrame: CIImage?
        private var lastSize: CGSize = .zero
        private var lastSubmission = -Double.infinity
        private let inFlight = DispatchSemaphore(value: 2)

        init(camera: CameraManager) {
            self.camera = camera
            self.commandQueue = camera.pipeline.device?.makeCommandQueue()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            // Capture and the display link run at independent rates. Submitting
            // the same frame repeatedly starves Vision on slower devices.
            let dstSize = view.drawableSize
            let now = ProcessInfo.processInfo.systemUptime
            // A drawable submitted while the view was attaching can be lost
            // or replaced. Refresh a stationary source at most twice a second.
            guard view.window != nil, let ciImage = camera.latestCIImage,
                  ciImage !== lastFrame || dstSize != lastSize || now - lastSubmission >= 0.5,
                  dstSize.width > 0, dstSize.height > 0,
                  ciImage.extent.width > 0, ciImage.extent.height > 0,
                  inFlight.wait(timeout: .now()) == .success else { return }
            let slot = inFlight
            guard
                  let drawable = view.currentDrawable,
                  let queue = commandQueue,
                  let cmd = queue.makeCommandBuffer() else { slot.signal(); return }
            cmd.addCompletedHandler { _ in slot.signal() }
            lastFrame = ciImage
            lastSize = dstSize
            lastSubmission = now

            let scaleX = dstSize.width / ciImage.extent.width
            let scaleY = dstSize.height / ciImage.extent.height
            let scale = max(scaleX, scaleY)
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (dstSize.width - scaled.extent.width) * 0.5 - scaled.extent.origin.x
            let dy = (dstSize.height - scaled.extent.height) * 0.5 - scaled.extent.origin.y
            let centered = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))

            camera.pipeline.context.render(
                centered,
                to: drawable.texture,
                commandBuffer: cmd,
                bounds: CGRect(origin: .zero, size: dstSize),
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )
            cmd.present(drawable)
            cmd.commit()
        }
    }
}
