@preconcurrency import AVFoundation
import CoreImage
import CoreMotion
import Photos
import SwiftUI

struct Lens: Identifiable, Equatable {
    let id: String
    let device: AVCaptureDevice
    let label: String
}

/// คุมกล้องทั้งหมด งานหนักทำบน `queue` ส่วนค่าที่หน้าจอใช้ อัปเดตบนเธรดหลัก
final class CameraModel: NSObject, ObservableObject, @unchecked Sendable {
    enum Access { case unknown, granted, denied }

    @Published var access: Access = .unknown
    @Published var lenses: [Lens] = []
    @Published var lens: Lens?
    @Published var isFront = false
    @Published var zoom: CGFloat = 1

    @Published var ev: Float = 0
    @Published var evRange: ClosedRange<Float> = -2...2
    @Published var isManualExposure = false
    @Published var iso: Float = 100
    @Published var isoRange: ClosedRange<Float> = 25...3200
    @Published var shutter: Double = 1.0 / 60
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000)...1
    @Published var isManualWB = false
    @Published var kelvin: Float = 5000
    @Published var isManualFocus = false
    @Published var canManualFocus = false
    @Published var focus: Float = 0.5

    @Published var flash: AVCaptureDevice.FlashMode = .off
    @Published var hasFlash = false
    @Published var rawAvailable = false
    @Published var rawOn = false
    @Published var highResAvailable = false
    @Published var highResOn = false

    @Published var histogram = [Float](repeating: 0, count: 64)
    @Published var roll: Double = 0
    @Published var isSaving = false
    @Published var lastPhoto: UIImage?
    @Published var message: String?

    let renderer = PreviewRenderer()

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "pcam.session")
    private let videoQueue = DispatchQueue(label: "pcam.video")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let motion = CMMotionManager()
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var processors: [Int64: PhotoProcessor] = [:]
    private var meterTimer: Timer?
    private var isConfigured = false
    private var frameCount = 0
    /// มุมที่ทำให้ภาพตั้งตรงเมื่อถือแนวตั้ง แต่ละกล้องไม่เท่ากัน (แตะเฉพาะบน `queue`)
    private var portraitAngle: CGFloat = 90
    private var didCorrectAngle = false

    // MARK: เปิด / ปิดกล้อง

    func start() {
        Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            access = allowed ? .granted : .denied
            guard allowed else { return }
            if !isConfigured {
                isConfigured = true
                configureOutputs()
                selectPosition(front: false)
            }
            queue.async { if !self.session.isRunning { self.session.startRunning() } }
            startMeters()
        }
    }

    func stop() {
        meterTimer?.invalidate()
        meterTimer = nil
        motion.stopDeviceMotionUpdates()
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configureOutputs() {
        queue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
            if self.session.canAddOutput(self.videoOutput) { self.session.addOutput(self.videoOutput) }
            if self.session.canAddOutput(self.photoOutput) { self.session.addOutput(self.photoOutput) }
            self.photoOutput.maxPhotoQualityPrioritization = .quality
            self.session.commitConfiguration()
        }
    }

    // MARK: เลนส์

    func selectPosition(front: Bool) {
        isFront = front
        lenses = Self.findLenses(front: front)
        if let first = lenses.first(where: { $0.device.deviceType == .builtInWideAngleCamera }) ?? lenses.first {
            select(first)
        } else {
            message = "ไม่พบกล้องในเครื่องนี้"
        }
    }

    private static func findLenses(front: Bool) -> [Lens] {
        let position: AVCaptureDevice.Position = front ? .front : .back
        if front {
            let found = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: position).devices
            return found.prefix(1).map { Lens(id: $0.uniqueID, device: $0, label: "1x") }
        }
        let singles = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video, position: position).devices
        // กล้องรวมบอกกำลังขยายจริงของแต่ละเลนส์
        let combined = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera],
            mediaType: .video, position: position).devices.first
        var factors: [String: Double] = [:]
        if let combined {
            let steps = [1.0] + combined.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
            let parts = combined.constituentDevices
            if let wide = parts.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }), wide < steps.count {
                for (i, part) in parts.enumerated() where i < steps.count {
                    factors[part.uniqueID] = steps[i] / steps[wide]
                }
            }
        }
        let fallback: [AVCaptureDevice.DeviceType: Double] = [
            .builtInUltraWideCamera: 0.5, .builtInWideAngleCamera: 1, .builtInTelephotoCamera: 2
        ]
        return singles
            .map { ($0, factors[$0.uniqueID] ?? fallback[$0.deviceType] ?? 1) }
            .sorted { $0.1 < $1.1 }
            .map { Lens(id: $0.0.uniqueID, device: $0.0, label: String(format: "%gx", ($0.1 * 10).rounded() / 10)) }
    }

    func select(_ newLens: Lens) {
        lens = newLens
        zoom = 1
        ev = 0
        isManualExposure = false
        isManualWB = false
        isManualFocus = false
        let device = newLens.device
        let front = isFront
        queue.async {
            self.session.beginConfiguration()
            if let old = self.input { self.session.removeInput(old) }
            self.input = nil
            if let new = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(new) {
                self.session.addInput(new)
                self.input = new
            }
            // เซ็นเซอร์กล้องหน้าของ iPhone 17 ขึ้นไปวางคนละทิศกับรุ่นก่อน
            // จึงคิดมุมจากค่าเริ่มต้นของกล้องตัวนั้น ห้ามใส่ 90 ตายตัว
            let defaultAngle = self.videoOutput.connection(with: .video)?.videoRotationAngle ?? 0
            self.portraitAngle = (defaultAngle + 90).truncatingRemainder(dividingBy: 360)
            self.didCorrectAngle = false
            for output in [self.videoOutput, self.photoOutput] as [AVCaptureOutput] {
                guard let connection = output.connection(with: .video) else { continue }
                if connection.isVideoRotationAngleSupported(self.portraitAngle) {
                    connection.videoRotationAngle = self.portraitAngle
                }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = front
                }
            }
            self.session.commitConfiguration()
            // ต้องอ่านหลัง commit เพราะรูปแบบกล้องที่ใช้จริงจะถูกเลือกตอนนั้น
            let sizes = Self.photoSizes(device)
            if let largest = sizes.last { self.photoOutput.maxPhotoDimensions = largest }
            self.rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)

            self.configure(device) {
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                device.setExposureTargetBias(0, completionHandler: nil)
                device.videoZoomFactor = 1
            }

            let format = device.activeFormat
            let raw = self.photoOutput.availableRawPhotoPixelFormatTypes
                .contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            let flashOK = self.photoOutput.supportedFlashModes.contains(.on)
            let isoMin = format.minISO, isoMax = format.maxISO
            let fastest = max(format.minExposureDuration.seconds, 1.0 / 16000)
            let slowest = min(format.maxExposureDuration.seconds, 1)
            let evLimit = min(3, device.maxExposureTargetBias)
            let manualFocus = device.isLockingFocusWithCustomLensPositionSupported
            DispatchQueue.main.async {
                self.isoRange = isoMin...max(isoMin + 1, isoMax)
                self.shutterRange = fastest...max(fastest * 2, slowest)
                self.evRange = -max(evLimit, 0.5)...max(evLimit, 0.5)
                self.canManualFocus = manualFocus
                self.rawAvailable = raw
                self.highResAvailable = sizes.count > 1
                self.hasFlash = flashOK
                if !flashOK { self.flash = .off }
                if !raw { self.rawOn = false }
                if sizes.count < 2 { self.highResOn = false }
            }
        }
    }

    private static func photoSizes(_ device: AVCaptureDevice) -> [CMVideoDimensions] {
        device.activeFormat.supportedMaxPhotoDimensions.sorted {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
    }

    private func configure(_ device: AVCaptureDevice, _ change: () -> Void) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        change()
        device.unlockForConfiguration()
    }

    private func adjust(_ change: @escaping (AVCaptureDevice) -> Void) {
        queue.async {
            guard let device = self.input?.device else { return }
            self.configure(device) { change(device) }
        }
    }

    // MARK: แสง สี โฟกัส

    func setZoom(_ value: CGFloat) {
        guard let device = lens?.device else { return }
        zoom = min(max(1, value), min(8, device.activeFormat.videoMaxZoomFactor))
        let target = zoom
        adjust { $0.videoZoomFactor = min(target, $0.activeFormat.videoMaxZoomFactor) }
    }

    func setEV(_ value: Float) {
        ev = value
        if isManualExposure { setAutoExposure() }
        adjust { $0.setExposureTargetBias(min(max(value, $0.minExposureTargetBias), $0.maxExposureTargetBias), completionHandler: nil) }
    }

    func setISO(_ value: Float) {
        iso = value
        applyManualExposure()
    }

    func setShutter(_ value: Double) {
        shutter = value
        applyManualExposure()
    }

    private func applyManualExposure() {
        isManualExposure = true
        let wantedISO = iso
        let wantedShutter = shutter
        adjust { device in
            guard device.isExposureModeSupported(.custom) else { return }
            let format = device.activeFormat
            var time = CMTime(seconds: wantedShutter, preferredTimescale: 1_000_000_000)
            time = CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(format.maxExposureDuration, time))
            device.setExposureModeCustom(duration: time, iso: min(max(wantedISO, format.minISO), format.maxISO),
                                         completionHandler: nil)
        }
    }

    func setAutoExposure() {
        isManualExposure = false
        adjust { if $0.isExposureModeSupported(.continuousAutoExposure) { $0.exposureMode = .continuousAutoExposure } }
    }

    func setKelvin(_ value: Float) {
        kelvin = value
        isManualWB = true
        adjust { device in
            guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
            var gains = device.deviceWhiteBalanceGains(
                for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: value, tint: 0))
            let limit = device.maxWhiteBalanceGain
            gains.redGain = min(max(1, gains.redGain), limit)
            gains.greenGain = min(max(1, gains.greenGain), limit)
            gains.blueGain = min(max(1, gains.blueGain), limit)
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
    }

    func setAutoWB() {
        isManualWB = false
        adjust {
            if $0.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { $0.whiteBalanceMode = .continuousAutoWhiteBalance }
        }
    }

    func setFocus(_ value: Float) {
        guard canManualFocus else { return }
        focus = value
        isManualFocus = true
        adjust { device in
            guard device.isLockingFocusWithCustomLensPositionSupported else { return }
            device.setFocusModeLocked(lensPosition: min(max(value, 0), 1), completionHandler: nil)
        }
    }

    func setAutoFocus() {
        isManualFocus = false
        adjust { if $0.isFocusModeSupported(.continuousAutoFocus) { $0.focusMode = .continuousAutoFocus } }
    }

    /// จุดที่แตะ (0...1 ในกรอบภาพ) → โฟกัสและวัดแสงตรงนั้น
    func focusAndMeter(at point: CGPoint, ratio: FrameRatio) {
        let full: CGFloat = 3.0 / 4.0
        var u = point.x, v = point.y
        if ratio.portrait < full {
            u = 0.5 + (u - 0.5) * (ratio.portrait / full)
        } else {
            v = 0.5 + (v - 0.5) * (full / ratio.portrait)
        }
        let across = isFront ? 1 - u : u
        let keepExposure = isManualExposure
        isManualFocus = false
        adjust { device in
            // แปลงจากภาพแนวตั้งกลับเป็นพิกัดของเซ็นเซอร์
            let target: CGPoint
            switch self.portraitAngle {
            case 0: target = CGPoint(x: across, y: v)
            case 180: target = CGPoint(x: 1 - across, y: 1 - v)
            case 270: target = CGPoint(x: 1 - v, y: across)
            default: target = CGPoint(x: v, y: 1 - across)
            }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = target
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            }
            if !keepExposure, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = target
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            }
        }
    }

    // MARK: ค่าที่อ่านจากกล้อง

    private func startMeters() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.readMeters()
        }
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 15
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity else { return }
            guard abs(g.z) < 0.85 else { return }
            let angle = atan2(g.x, -g.y) * 180 / .pi
            if abs(angle - self.roll) > 0.2 { self.roll = angle }
        }
    }

    private func readMeters() {
        guard let device = lens?.device else { return }
        if !isManualExposure {
            iso = device.iso
            let seconds = device.exposureDuration.seconds
            if seconds.isFinite, seconds > 0 { shutter = seconds }
        }
        if !isManualFocus { focus = device.lensPosition }
        if !isManualWB {
            let gains = device.deviceWhiteBalanceGains
            let limit = device.maxWhiteBalanceGain
            if [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy({ $0 >= 1 && $0 <= limit }) {
                kelvin = device.temperatureAndTintValues(for: gains).temperature
            }
        }
    }

    // MARK: ถ่ายภาพ

    func capture() {
        guard access == .granted, !isSaving else { return }
        isSaving = true
        let recipe = renderer.recipe
        let context = renderer.context
        let flashMode: AVCaptureDevice.FlashMode = isManualExposure ? .off : flash
        let wantsRaw = rawOn && zoom == 1
        let wantsHighRes = highResOn
        let manual = isManualExposure

        queue.async {
            guard let device = self.input?.device,
                  self.session.isRunning,
                  let connection = self.photoOutput.connection(with: .video), connection.isActive else {
                DispatchQueue.main.async {
                    self.isSaving = false
                    self.message = "กล้องยังไม่พร้อม ลองอีกครั้ง"
                }
                return
            }
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }

            let codec: AVVideoCodecType = self.photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
            let format = [AVVideoCodecKey: codec]
            let rawType = wantsRaw ? self.photoOutput.availableRawPhotoPixelFormatTypes
                .first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) } : nil
            let settings: AVCapturePhotoSettings
            if let rawType {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawType, processedFormat: format)
                settings.photoQualityPrioritization = .speed
            } else {
                settings = AVCapturePhotoSettings(format: format)
                settings.photoQualityPrioritization = manual ? .speed : .balanced
            }
            let sizes = Self.photoSizes(device)
            if let size = (wantsHighRes && rawType == nil) ? sizes.last : sizes.first {
                settings.maxPhotoDimensions = size
            }
            if self.photoOutput.supportedFlashModes.contains(flashMode) { settings.flashMode = flashMode }

            let id = settings.uniqueID
            let processor = PhotoProcessor(recipe: recipe, context: context) { image, error in
                self.queue.async { self.processors[id] = nil }
                DispatchQueue.main.async {
                    self.isSaving = false
                    if let image { self.lastPhoto = image }
                    if let error { self.message = error }
                }
            }
            self.processors[id] = processor
            self.photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // หน้าจอล็อกแนวตั้ง ถ้าภาพสดยังออกมาแนวนอน แปลว่ามุมยังผิดอยู่
        if CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer) {
            queue.async { self.correctSidewaysPreview() }
        }
        renderer.push(buffer)
        frameCount += 1
        guard frameCount % 6 == 0, let bins = Self.histogram(of: buffer) else { return }
        DispatchQueue.main.async { self.histogram = bins }
    }

    /// แก้ให้ครั้งเดียวต่อการสลับกล้องหนึ่งครั้ง
    private func correctSidewaysPreview() {
        guard !didCorrectAngle, let connection = videoOutput.connection(with: .video) else { return }
        didCorrectAngle = true
        let angle: CGFloat = portraitAngle == 0 ? 90 : 0
        guard connection.isVideoRotationAngleSupported(angle) else { return }
        portraitAngle = angle
        connection.videoRotationAngle = angle
    }

    private static func histogram(of buffer: CVPixelBuffer) -> [Float]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var counts = [Int](repeating: 0, count: 64)
        for y in Swift.stride(from: 0, to: height, by: 8) {
            for x in Swift.stride(from: 0, to: width, by: 8) {
                counts[Int(pixels[y * stride + x]) >> 2] += 1
            }
        }
        // ตัดแท่งขอบสุดออกจากการหาค่าสูงสุด กราฟจะได้ไม่แบน
        let peak = max(1, counts[1..<63].max() ?? 1)
        return counts.map { min(1, Float($0) / Float(peak)) }
    }
}

/// รับภาพจากกล้อง → ใส่ฟิลเตอร์ → บันทึกลงแอปรูปภาพ
final class PhotoProcessor: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let recipe: Recipe
    private let context: CIContext
    private let done: (UIImage?, String?) -> Void
    private var processed: Data?
    private var raw: Data?

    init(recipe: Recipe, context: CIContext, done: @escaping (UIImage?, String?) -> Void) {
        self.recipe = recipe
        self.context = context
        self.done = done
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil else { return }
        if photo.isRawPhoto {
            raw = photo.fileDataRepresentation()
        } else {
            processed = photo.fileDataRepresentation()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard error == nil, let processed else {
            done(nil, "ถ่ายไม่สำเร็จ: " + (error?.localizedDescription ?? "ไม่มีข้อมูลภาพ"))
            return
        }
        guard let source = CIImage(data: processed, options: [.applyOrientationProperty: true]) else {
            done(nil, "แปลงภาพไม่สำเร็จ")
            return
        }
        var properties = source.properties
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        var image = recipe.render(source)
        image = image
            .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .settingProperties(properties)

        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let data = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: PreviewRenderer.colorSpace,
                                                    options: [quality: 0.92]) else {
            done(nil, "บันทึกภาพไม่สำเร็จ")
            return
        }
        save(data, thumbnail: thumbnail(of: image))
    }

    private func thumbnail(of image: CIImage) -> UIImage? {
        let scale = 240 / max(image.extent.width, image.extent.height)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(small, from: small.extent).map { UIImage(cgImage: $0) }
    }

    private func save(_ data: Data, thumbnail: UIImage?) {
        let raw = raw
        let done = done
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                done(nil, "ยังไม่ได้อนุญาตให้บันทึกรูป เปิดได้ที่ การตั้งค่า > P-Cam")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                if let raw { request.addResource(with: .alternatePhoto, data: raw, options: nil) }
            } completionHandler: { ok, error in
                done(ok ? thumbnail : nil, ok ? nil : "บันทึกไม่สำเร็จ: " + (error?.localizedDescription ?? ""))
            }
        }
    }
}
