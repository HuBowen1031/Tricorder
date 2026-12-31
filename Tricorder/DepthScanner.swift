import Foundation
import Combine
#if os(iOS)
import AVFoundation
#endif

@MainActor
final class DepthScanner: ObservableObject {
    @Published private(set) var map: DepthMap?
    @Published private(set) var frozen = false
    @Published private(set) var showingCloud = false
    @Published private(set) var acquiring = false
    @Published private(set) var cloud: PointCloud?
    @Published private(set) var issue: String?
    @Published private(set) var marks: [CGPoint] = []
    @Published private(set) var hint: String?
    @Published private(set) var hasCameraControl = false
    @Published var pose = CloudPose() {
        didSet {
            #if os(iOS)
            if oldValue.zoom != pose.zoom { receiver?.setZoom(pose.zoom) }
            #endif
        }
    }
    let demo: Bool
    private var active = false
    private var generation = 0
    private var timeout: Task<Void, Never>?
    #if os(iOS)
    private var receiver: DepthReceiver?
    #endif

    init(preview: Bool = false) {
        #if os(macOS)
        demo = true
        #else
        demo = preview
        #endif
        if demo { map = .example() }
    }

    var first: DepthMap.Hit? { map?.hit(at: marks.first ?? CGPoint(x: 0.5, y: 0.5)) }
    var second: DepthMap.Hit? { marks.count == 2 ? map?.hit(at: marks[1]) : nil }

    func target(_ point: CGPoint) {
        guard let map else { return }
        guard frozen else {
            marks = [point]
            return
        }
        guard map.hit(at: point) != nil else {
            hint = "NO RETURN · TRY ANOTHER POINT"
            return
        }
        hint = nil
        if marks.count >= 2 { marks.removeAll() }
        marks.append(point)
    }

    func clear() {
        marks.removeAll()
        hint = nil
    }

    // The purple bar still opens a held scan. The system picker needs the
    // capture session to stay running or all hardware controls disappear.
    func switchView() {
        if !showingCloud {
            guard let map, map.hasReturns else { return }
            if !frozen { toggleFreeze() }
        }
        setCloud(!showingCloud)
    }

    func selectLiveView(cloud: Bool) {
        guard active, !frozen, cloud != showingCloud else { return }
        clear()
        setCloud(cloud)
    }

    private func setCloud(_ enabled: Bool) {
        showingCloud = enabled
        cloud = enabled ? map.flatMap(PointCloud.init) : nil
        hint = nil
        pose = CloudPose(pivot: cloud?.orbitDepth)
        #if os(iOS)
        receiver?.setCloud(enabled)
        #endif
    }

    func zoomLiveCloud(to value: Float) {
        guard active, !frozen, showingCloud, value.isFinite else { return }
        pose.zoom = min(CloudPose.zoomRange.upperBound, max(CloudPose.zoomRange.lowerBound, value))
    }

    func toggleFreeze() {
        guard map != nil else { return }
        frozen.toggle()
        clear()
        if frozen { stop() } else { start() }
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if value { start() } else {
            stop()
            if !frozen && !demo {
                map = nil
                cloud = nil
            }
        }
    }

    func accept(_ map: DepthMap, cloud: PointCloud?) {
        guard active, !frozen else { return }
        self.map = map
        if showingCloud {
            self.cloud = cloud
            if pose.pivot == nil, let cloud { pose.pivot = cloud.orbitDepth }
        }
        if acquiring { acquiring = false }
    }

    private func stop() {
        generation += 1
        if hasCameraControl { hasCameraControl = false }
        acquiring = false
        timeout?.cancel()
        timeout = nil
        #if os(iOS)
        receiver?.stop()
        receiver = nil
        #endif
    }

    private func fail(_ message: String) {
        stop()
        map = nil
        cloud = nil
        issue = message
    }

    func start() {
        guard active, !frozen, !demo else { return }
        stop()
        issue = nil
        // Keep the held cloud visible until the camera returns its first frame.
        if !showingCloud { map = nil }
        acquiring = true
        #if os(iOS)
        let token = generation
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.start()
                }
            }
            return
        case .authorized: break
        default: return fail("To scan, allow camera access in Settings → Privacy & Security → Camera → Tricorder.")
        }

        #if DEBUG
        var delivered = 0
        var firstCloudTime = 0.0
        #endif
        let receiver = DepthReceiver(buildCloud: showingCloud, zoom: pose.zoom) { [weak self] result in
            guard let self, self.generation == token else { return }
            switch result {
            case .frame(let map, let cloud):
                self.accept(map, cloud: cloud)
                #if DEBUG
                if self.showingCloud, cloud != nil, delivered < 30 {
                    let now = ProcessInfo.processInfo.systemUptime
                    if delivered == 0 { firstCloudTime = now }
                    delivered += 1
                    if delivered == 30 {
                        print(String(format: "LiDAR: live 3D delivered 30 clouds at %.1f Hz", 29 / (now - firstCloudTime)))
                    }
                }
                #endif
            case .cameraControl: self.hasCameraControl = true
            case .view(let cloud):
                self.selectLiveView(cloud: cloud)
                #if DEBUG
                print("LiDAR: hardware view", cloud ? "3D" : "2D")
                #endif
            case .zoom(let value): self.zoomLiveCloud(to: value)
            case .failure(let message): self.fail(message)
            }
        }
        self.receiver = receiver
        receiver.start()

        // A stalled camera must never leave a frozen number marked LIVE.
        timeout = Task { [weak self] in
            var last: CGImage?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(last == nil ? 8 : 2))
                guard !Task.isCancelled, let self, self.generation == token else { return }
                guard !self.acquiring, let image = self.map?.image, image !== last else {
                    self.fail("No fresh LiDAR frames. Uncover the rear sensor and retry.")
                    return
                }
                last = image
            }
        }
        #endif
    }
}

#if os(iOS)
// The scan needs only one calibrated depth image at a time. No world tracking
// or video data output is required. Serialize hardware access across restarts.
private final class DepthReceiver: NSObject, AVCaptureDepthDataOutputDelegate {
    enum Output {
        case frame(DepthMap, PointCloud?)
        case cameraControl
        case view(Bool)
        case zoom(Float)
        case failure(String)
    }

    private static let queue = DispatchQueue(label: "Tricorder.depth", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let output = AVCaptureDepthDataOutput()
    private let deliver: @MainActor (Output) -> Void
    private let pending = DispatchSemaphore(value: 1)
    private var buildCloud: Bool
    private let initialZoom: Float
    private var lastTime = -Double.infinity
    #if DEBUG
    private var hadReturns: Bool?
    #endif

    init(buildCloud: Bool, zoom: Float, deliver: @escaping @MainActor (Output) -> Void) {
        self.buildCloud = buildCloud
        self.initialZoom = zoom
        self.deliver = deliver
    }

    func setCloud(_ enabled: Bool) {
        Self.queue.async { [self] in
            buildCloud = enabled
            if #available(iOS 18, *) {
                for control in session.controls {
                    (control as? AVCaptureIndexPicker)?.selectedIndex = enabled ? 1 : 0
                    (control as? AVCaptureSlider)?.isEnabled = enabled
                }
            }
        }
    }

    func setZoom(_ zoom: Float) {
        if #available(iOS 18, *) {
            Self.queue.async { [self] in
                for case let slider as AVCaptureSlider in session.controls where slider.value != zoom {
                    slider.value = zoom
                }
            }
        }
    }

    func start() {
        Self.queue.async { [self] in
            do {
                try configure()
                session.startRunning()
            } catch {
                DispatchQueue.main.async { [deliver] in deliver(.failure(error.localizedDescription)) }
            }
        }
    }

    func stop() {
        Self.queue.async { [self] in
            if #available(iOS 18, *), session.supportsControls {
                session.setControlsDelegate(nil, queue: nil)
            }
            output.setDelegate(nil, callbackQueue: nil)
            session.stopRunning()
        }
    }

    private enum CaptureError: LocalizedError {
        case unavailable, format, connection
        var errorDescription: String? {
            switch self {
            case .unavailable: "This device has no available rear LiDAR camera."
            case .format: "No compatible LiDAR depth format was found."
            case .connection: "Unable to connect to LiDAR. Close other camera apps and retry."
            }
        }
    }

    private func configure() throws {
        guard let camera = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
        else { throw CaptureError.unavailable }
        let input = try AVCaptureDeviceInput(device: camera)
        let formats = camera.formats.filter { !$0.supportedDepthDataFormats.isEmpty && !$0.isVideoBinned }
        let preferred = formats.filter {
            $0.formatDescription.dimensions.width == 1920 &&
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        guard let video = preferred.last ?? formats.last(where: { $0.formatDescription.dimensions.width == 1920 })
                ?? formats.first ?? camera.formats.first(where: { !$0.supportedDepthDataFormats.isEmpty }),
              let depth = video.supportedDepthDataFormats.filter({
                  [kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DepthFloat32].contains(CMFormatDescriptionGetMediaSubType($0.formatDescription))
              }).max(by: { $0.formatDescription.dimensions.width < $1.formatDescription.dimensions.width })
        else { throw CaptureError.format }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw CaptureError.connection }
        session.addInput(input)
        session.sessionPreset = .inputPriority
        try camera.lockForConfiguration()
        camera.activeFormat = video
        camera.activeDepthDataFormat = depth
        camera.unlockForConfiguration()

        guard session.canAddOutput(output) else { throw CaptureError.connection }
        session.addOutput(output)
        output.isFilteringEnabled = true
        output.alwaysDiscardsLateDepthData = true
        output.setDelegate(self, callbackQueue: Self.queue)
        guard let connection = output.connection(with: .depthData) else { throw CaptureError.connection }
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        connection.isEnabled = true
        if #available(iOS 18, *), session.supportsControls { configureControls() }
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput data: AVDepthData,
                         timestamp: CMTime, connection: AVCaptureConnection) {
        guard timestamp.seconds - lastTime >= 1.0 / 12 else { return }
        #if DEBUG
        if !lastTime.isFinite {
            print("LiDAR: depth received, absolute", data.depthDataAccuracy == .absolute,
                  "calibrated", data.cameraCalibrationData != nil)
        }
        #endif
        lastTime = timestamp.seconds
        guard data.depthDataAccuracy == .absolute, let calibration = data.cameraCalibrationData else { return }
        let converted = data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let depth = converted.depthDataMap
        let width = CVPixelBufferGetWidth(depth), height = CVPixelBufferGetHeight(depth)
        guard let depths: [Float] = Self.copyRows(depth, width, height) else { return }
        let k = calibration.intrinsicMatrix
        let size = calibration.intrinsicMatrixReferenceDimensions
        let scale = SIMD2(Double(width) / size.width, Double(height) / size.height)
        let focal = SIMD2(Double(k[0,0]), Double(k[1,1])) * scale
        let principal = (SIMD2(Double(k[2,0]), Double(k[2,1])) + 0.5) * scale - 0.5
        // Check local agreement as well as the quality of the filtered frame.
        let levels = [UInt8](repeating: data.depthDataQuality == .high ? 2 : 1, count: depths.count)
        let center = calibration.lensDistortionCenter
        let optical = (SIMD2(Double(center.x), Double(center.y)) + 0.5) * scale - 0.5
        let table = calibration.inverseLensDistortionLookupTable?.withUnsafeBytes {
            Array($0.bindMemory(to: Float.self))
        } ?? []
        guard let map = DepthMap(width: width, height: height, depth: depths, confidence: levels,
                                 focal: focal, principal: principal, opticalCenter: optical, inverseDistortion: table) else { return }
        #if DEBUG
        if hadReturns != map.hasReturns {
            print("LiDAR: depth format", width, height, "filtered", data.isDepthDataFiltered,
                  "has valid returns", map.hasReturns, "all NaN", depths.allSatisfy { $0.isNaN })
            hadReturns = map.hasReturns
        }
        #endif
        // Skip a frame if the UI is still processing the previous one.
        guard pending.wait(timeout: .now()) == .success else { return }
        let cloud = buildCloud ? PointCloud(map) : nil
        DispatchQueue.main.async { [deliver, pending] in
            defer { pending.signal() }
            deliver(.frame(map, cloud))
        }
    }

    private static func copyRows<T>(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> [T]? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard stride >= width * MemoryLayout<T>.stride,
              let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var result = [T]()
        result.reserveCapacity(width * height)
        for row in 0..<height {
            let start = base.advanced(by: row * stride).assumingMemoryBound(to: T.self)
            result.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        return result
    }

}

@available(iOS 18, *)
extension DepthReceiver: AVCaptureSessionControlsDelegate {
    private func configureControls() {
        session.setControlsDelegate(self, queue: Self.queue)
        let picker = AVCaptureIndexPicker("View", symbolName: "cube",
                                          localizedIndexTitles: ["2D", "3D"])
        picker.selectedIndex = buildCloud ? 1 : 0
        picker.setActionQueue(Self.queue) { [deliver] index in
            DispatchQueue.main.async { deliver(.view(index == 1)) }
        }
        let zoom = AVCaptureSlider("3D Zoom", symbolName: "magnifyingglass",
                                   in: CloudPose.zoomRange)
        zoom.value = initialZoom
        zoom.localizedValueFormat = "%@×"
        zoom.prominentValues = [0.5, 1, 2, 4, 8]
        zoom.isEnabled = buildCloud
        zoom.setActionQueue(Self.queue) { [deliver] value in
            DispatchQueue.main.async { deliver(.zoom(value)) }
        }
        if session.canAddControl(picker) { session.addControl(picker) }
        if session.canAddControl(zoom) { session.addControl(zoom) }
        DispatchQueue.main.async { [deliver] in deliver(.cameraControl) }
        #if DEBUG
        print("LiDAR: Camera Control configured", session.controls.count)
        #endif
    }

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        #if DEBUG
        print("LiDAR: Camera Control active")
        #endif
    }
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
#endif
