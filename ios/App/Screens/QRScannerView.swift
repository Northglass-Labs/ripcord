import AVFoundation
import SwiftUI
import UIKit

/// The camera, asked for only when this screen opens. Reports the first QR code it reads.
struct ScannerScreen: View {
    let onCode: @MainActor (String) -> Void
    /// Called when the person would rather paste the link; the caller closes the scanner.
    let onPaste: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access = Access.checking
    @State private var torchOn = false

    enum Access { case checking, allowed, denied, noCamera }

    var body: some View {
        ZStack {
            switch access {
            case .checking:
                Color.black.ignoresSafeArea()
                ProgressView().tint(.white)
            case .allowed:
                camera
            case .denied:
                unavailable(
                    "Camera access is off",
                    "Turn it on for Ripcord in Settings, or paste the pairing link instead.", settings: true)
            case .noCamera:
                unavailable("No camera on this device", "Paste the pairing link instead.", settings: false)
            }
        }
        .task { access = await Self.requestAccess() }
    }

    // MARK: Camera

    private var camera: some View {
        ZStack {
            QRScannerView(torchOn: torchOn) { code in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                torchOn = false
                onCode(code)
            }
            .ignoresSafeArea()
            .accessibilityLabel("Camera view. Point it at the code on your computer.")
            GeometryReader { proxy in
                let side = min(proxy.size.width - 64, proxy.size.height * 0.45, 320)
                let window = CGRect(
                    x: (proxy.size.width - side) / 2, y: max(proxy.safeAreaInsets.top + 120, proxy.size.height * 0.28),
                    width: side, height: side)
                ZStack(alignment: .topLeading) {
                    ScannerSurround(window: window)
                        .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                        .ignoresSafeArea()
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white, lineWidth: 3)
                        .frame(width: window.width, height: window.height)
                        .offset(x: window.minX, y: window.minY)
                    Text("Point at the code on your computer")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(width: max(window.width, min(proxy.size.width - 48, 360)))
                        .offset(x: (proxy.size.width - max(window.width, min(proxy.size.width - 48, 360))) / 2, y: window.maxY + 20)
                }
            }
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
            VStack {
                HStack {
                    closeButton
                    Spacer()
                    if Self.hasTorch { torchButton }
                }
                Spacer()
                pasteInstead(onDark: true)
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .onDisappear { torchOn = false }
    }

    private var closeButton: some View {
        Button("Close") { dismiss() }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(.black.opacity(0.55), in: Capsule())
            .accessibilityIdentifier("scanner-close")
    }

    private var torchButton: some View {
        Button {
            torchOn.toggle()
        } label: {
            Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.55), in: Circle())
        }
        .accessibilityLabel("Torch")
        .accessibilityValue(torchOn ? "On" : "Off")
        .accessibilityIdentifier("scanner-torch")
    }

    private func pasteInstead(onDark: Bool) -> some View {
        Button {
            onPaste()
        } label: {
            Text("Paste the link instead")
                .font(.body.weight(.semibold))
                .foregroundStyle(onDark ? Color.white : Color.accentColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 16)
                .background(onDark ? Color.black.opacity(0.55) : Color.clear, in: Capsule())
        }
        .accessibilityIdentifier("scanner-paste-instead")
    }

    // MARK: No camera

    private func unavailable(_ title: String, _ detail: String, settings: Bool) -> some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "video.slash.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Palette.quiet)
                        .accessibilityHidden(true)
                    Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        .accessibilityIdentifier("scanner-unavailable-title")
                    Text(detail).font(.body).multilineTextAlignment(.center)
                    if settings {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.ripcordProminent)
                        .accessibilityIdentifier("scanner-open-settings")
                    }
                    pasteInstead(onDark: false)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Scan the code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close").accessibilityIdentifier("scanner-close")
                }
            }
        }
    }

    // MARK: Access

    private static var hasTorch: Bool { AVCaptureDevice.default(for: .video)?.hasTorch == true }

    private static func requestAccess() async -> Access {
        #if DEBUG
            // A fixture launch can show the camera-denied state, which the simulator cannot reach by itself.
            if AppModel.shared.fixture != nil, let flag = CommandLine.arguments.firstIndex(of: "-RipcordScannerAccess"),
                CommandLine.arguments.indices.contains(flag + 1), CommandLine.arguments[flag + 1] == "denied"
            {
                return .denied
            }
        #endif
        guard AVCaptureDevice.default(for: .video) != nil else { return .noCamera }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .allowed
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
        default: return .denied
        }
    }
}

/// The dimmed surround: the whole screen with a rounded window cut out (fill with the even-odd rule).
private struct ScannerSurround: Shape {
    let window: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -200, dy: -200))
        path.addRoundedRect(in: window, cornerSize: CGSize(width: 24, height: 24), style: .continuous)
        return path
    }
}

/// Wraps an `AVCaptureSession` so it can be started and stopped off the main thread.
private final class CaptureBox: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.northglass.ripcord.scanner")

    func start() { queue.async { [self] in if !session.isRunning { session.startRunning() } } }
    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() } } }
}

struct QRScannerView: UIViewControllerRepresentable {
    var torchOn = false
    let onCode: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) { controller.setTorch(torchOn) }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: (@MainActor (String) -> Void)?
    private let capture = CaptureBox()
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device)
        else { return }
        let session = capture.session
        guard session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    /// Turns the torch on or off when the device has one.
    func setTorch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch, device.isTorchActive != on,
            (try? device.lockForConfiguration()) != nil
        else { return }
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        capture.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(false)
        capture.stop()
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        MainActor.assumeIsolated {
            guard !delivered else { return }
            delivered = true
            setTorch(false)
            capture.stop()
            onCode?(value)
        }
    }
}
