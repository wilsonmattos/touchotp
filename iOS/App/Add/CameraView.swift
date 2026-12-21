import AVFoundation
import SwiftUI
import UIKit

// What the add screen sees of the camera. The decisions are in ScanReading.
@MainActor @Observable final class Camera {
    enum State { case starting, on, paused, crowded, refused, missing }
    private(set) var state = State.starting
    private(set) var hint = ScanReading.Hint.point
    @ObservationIgnored var found: (String) -> Void = { _ in }
    @ObservationIgnored private(set) lazy var device = CameraDevice(self)
    @ObservationIgnored private var reading = ScanReading()
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var asking = false
    @ObservationIgnored private let cards: Bool
    // cards: looks for a person's code (People), not a setup code.
    init(cards: Bool = false) { self.cards = cards; hint = cards ? .pointCard : .point }

    // On while the person can see it, and never behind the lock screen.
    func run(_ on: Bool) {
        let restart = on && !wanted
        wanted = on
        guard on else { device.stop(); return }
        guard restart else { return }
        reading = ScanReading(cards:cards)
        show(reading.rest)
        #if DEBUG
        if Demo.screen == .cameraOff { state = .refused; return }
        // The simulator has no camera: with -scan, it "sees" a made-up person's code after a moment.
        if cards, let seen = DemoSharing.scanned {
            state = .missing
            Task { try? await Task.sleep(for:.seconds(1.5)); if wanted { run(false); found(seen) } }
            return
        }
        #endif
        guard CameraDevice.best != nil else { state = .missing; return }
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: state = .starting; device.start()
        case .notDetermined: ask()
        default: state = .refused
        }
    }
    // The question itself puts the cover up, so run is called again after it.
    private func ask() {
        guard !asking else { return }
        asking = true
        Task {      // waits for the person, so without a limit
            let yes = await AVCaptureDevice.requestAccess(for:.video)
            asking = false
            state = yes ? .starting : .refused
            if yes && wanted { device.start() }
        }
    }
    // News of the session counts only while there is one to talk about.
    fileprivate func became(_ next: State) {
        if wanted, state != .refused, state != .missing { state = next }
        if next == .on { device.level() }
    }
    fileprivate func saw(_ codes: [String?]) {
        guard wanted else { return }
        let link = reading.see(codes,at:Date())
        show(reading.hint)
        guard let link = link else { return }
        run(false)          // one code, once
        found(link)
    }
    func quiet() { reading.quiet(Date()); show(reading.hint) }
    private func show(_ next: ScanReading.Hint) { if hint != next { hint = next } }
}

// The capture session. It starts and stops on its own queue, because both
// wait for the hardware. Codes arrive on the main queue.
final class CameraDevice: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let session = AVCaptureSession(), queue = DispatchQueue(label:"com.rapidcrush.touchotp.camera",qos:.userInitiated)
    private var ready = false, running = false, tries = 0, pause = Camera.State.paused       // only on the queue
    private weak var camera: Camera?
    @MainActor private weak var layer: AVCaptureVideoPreviewLayer?
    @MainActor private var turning: AVCaptureDevice.RotationCoordinator?, turns: NSKeyValueObservation?
    private var listeners: [NSObjectProtocol] = []

    // The ones with a second lens change by themselves to the one that is sharp up close.
    static var best: AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInTripleCamera,.builtInDualWideCamera,.builtInWideAngleCamera],
                                         mediaType:.video,position:.back).devices.first ?? AVCaptureDevice.default(for:.video)
    }
    @MainActor init(_ camera: Camera) {
        self.camera = camera
        super.init()
        let center = NotificationCenter.default
        func on(_ name: Notification.Name,_ action: @escaping @Sendable (Notification) -> Void) {
            listeners.append(center.addObserver(forName:name,object:session,queue:nil,using:action))
        }
        // A call or another app can take the camera. iOS gives it back by itself.
        on(AVCaptureSession.wasInterruptedNotification) { [weak self] note in
            let why = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
            self?.paused(why == .videoDeviceNotAvailableWithMultipleForegroundApps ? .crowded : .paused)
        }
        on(AVCaptureSession.interruptionEndedNotification) { [weak self] _ in self?.resumed() }
        on(AVCaptureSession.runtimeErrorNotification) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self?.recover(always:error?.code == .mediaServicesWereReset)
        }
    }
    deinit { listeners.forEach(NotificationCenter.default.removeObserver) }

    func start() { queue.async { [self] in running = true; tries = 0; begin() } }
    func stop() { queue.async { [self] in running = false; if session.isRunning { session.stopRunning() } } }
    private func begin() {
        if !ready { ready = prepare() }
        guard ready else { tell(.missing); return }
        if !session.isRunning { session.startRunning() }
        tell(session.isInterrupted ? pause : session.isRunning ? .on : .missing)
    }
    // Most troubles pass. After three in one visit, say that there is no camera.
    private func recover(always: Bool) {
        queue.async { [self] in
            guard running else { return }
            if !always { tries += 1 }
            if tries <= 3 { begin() } else { tell(.missing) }
        }
    }
    // Both on the queue, so a short pause cannot end before it began.
    private func paused(_ why: Camera.State) { queue.async { [self] in pause = why; tell(why) } }
    private func resumed() { queue.async { [self] in tell(.on) } }
    private func tell(_ state: Camera.State) { Task { @MainActor [weak camera] in camera?.became(state) } }

    private func prepare() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        guard let lens = Self.best, let input = try? AVCaptureDeviceInput(device:lens), session.canAddInput(input) else { return false }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(self,queue:.main)
        // Start with the normal lens. Factor 1 is the widest one here.
        if let normal = lens.virtualDeviceSwitchOverVideoZoomFactors.first, (try? lens.lockForConfiguration()) != nil {
            lens.videoZoomFactor = CGFloat(truncating:normal)
            lens.unlockForConfiguration()
        }
        return true
    }
    @MainActor func attach(_ layer: AVCaptureVideoPreviewLayer) {
        self.layer = layer
        layer.videoGravity = .resizeAspectFill
        layer.session = session
        (turning,turns) = (nil,nil)
        level()
    }
    // An iPhone keeps the app upright. On an iPad the window turns, and the picture has to turn with it.
    @MainActor fileprivate func level() {
        guard Device.isPad, let layer = layer, let lens = Self.best else { return }
        if turning == nil {
            let next = AVCaptureDevice.RotationCoordinator(device:lens,previewLayer:layer)
            turning = next
            turns = next.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] _,_ in Task { @MainActor in self?.level() } }
        }
        guard let angle = turning?.videoRotationAngleForHorizonLevelPreview, let picture = layer.connection, picture.isVideoRotationAngleSupported(angle) else { return }
        picture.videoRotationAngle = angle
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput,didOutput objects: [AVMetadataObject],from connection: AVCaptureConnection) {
        MainActor.assumeIsolated {
            // The camera sees more than the screen shows. A code nobody can see must not count.
            let visible = objects.filter { code in
                guard let layer = layer, let place = layer.transformedMetadataObject(for:code) else { return true }
                return layer.bounds.intersects(place.bounds)
            }
            camera?.saw(visible.compactMap { $0 as? AVMetadataMachineReadableCodeObject }.map(\.stringValue))
        }
    }
}

// The live picture, or why there is none.
struct CameraView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    let camera: Camera
    var body: some View {
        ZStack {
            switch camera.state {
            case .starting, .on:
                Color.black
                CameraPicture(device:camera.device)
                if camera.state == .starting { ProgressView().tint(.white) }
                Finder().stroke(.white,style:StrokeStyle(lineWidth:5,lineCap:.round,lineJoin:.round))
                    .aspectRatio(1,contentMode:.fit).padding(36).opacity(0.9)
            case .paused: missing("The camera is busy","It comes back by itself when the other app is done.")
            case .crowded: missing(ScanReading.crowded.title,ScanReading.crowded.text)
            case .refused:
                missing("TouchOTP cannot use the camera","Allow it in Settings, or use one of the buttons below.") {
                    BigButton("Open Settings",symbol:"gear") { model.openSettings() }
                }
            case .missing: missing("The camera is not available","Use one of the buttons below.")
            }
        }
        .frame(maxWidth:.infinity,minHeight:220,maxHeight:.infinity)
        .clipShape(RoundedRectangle(cornerRadius:Metrics.corner+6,style:.continuous))
        .accessibilityElement(children:camera.state == .on || camera.state == .starting ? .ignore : .contain)
        .accessibilityLabel("Camera")
    }
    private func missing(_ title: String,_ text: String,@ViewBuilder button: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing:12) {
            Image(systemName:"camera.fill").font(.system(size:40)).foregroundStyle(Theme.tint).accessibilityHidden(true)
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            // At the largest sizes the title says enough, and the buttons move up.
            if !textSize.isAccessibilitySize { Text(text).font(.body).foregroundStyle(Color.primary.opacity(0.75)) }
            button().padding(.top,6)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal:false,vertical:true)
        .padding(20)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(uiColor:.secondarySystemBackground))
    }
}

private struct CameraPicture: UIViewRepresentable {
    let device: CameraDevice
    func makeUIView(context: Context) -> Picture {
        let view = Picture()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer { device.attach(layer) }
        return view
    }
    func updateUIView(_ view: Picture,context: Context) {}
    final class Picture: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self } }
}

// Four corners, so it is plain where to aim.
private struct Finder: Shape {
    func path(in r: CGRect) -> Path {
        let arm = r.width*0.16, bend = r.width*0.07
        return Path { p in
            for (x,y,dx,dy) in [(r.minX,r.minY,1.0,1.0),(r.maxX,r.minY,-1,1),(r.maxX,r.maxY,-1,-1),(r.minX,r.maxY,1,-1)] {
                p.move(to:CGPoint(x:x,y:y+dy*arm))
                p.addArc(tangent1End:CGPoint(x:x,y:y),tangent2End:CGPoint(x:x+dx*arm,y:y),radius:bend)
                p.addLine(to:CGPoint(x:x+dx*arm,y:y))
            }
        }
    }
}
