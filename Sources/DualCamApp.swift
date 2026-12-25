import SwiftUI
import AVFoundation
import Photos
import UIKit
import Combine

@main
struct DualCamApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
                .preferredColorScheme(.dark)
        }
    }
}

enum CameraMode: String, CaseIterable, Identifiable {
    case video = "VIDEO"
    case photo = "PHOTO"
    case dual = "DUAL"

    var id: String { rawValue }
}

final class CameraManager: NSObject, ObservableObject {
    @Published var authorized = false
    @Published var isRecording = false
    @Published var mode: CameraMode = .photo
    @Published var flashEnabled = false
    @Published var statusMessage = "Starting camera…"
    @Published var zoom: CGFloat = 1

    let singleSession = AVCaptureSession()
    let multiSession = AVCaptureMultiCamSession()
    let singlePreviewLayer = AVCaptureVideoPreviewLayer()
    let backPreviewLayer = AVCaptureVideoPreviewLayer()
    let frontPreviewLayer = AVCaptureVideoPreviewLayer()

    private let queue = DispatchQueue(label: "com.dualcam.camera")
    private let singlePhotoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let multiBackPhotoOutput = AVCapturePhotoOutput()
    private let multiFrontPhotoOutput = AVCapturePhotoOutput()
    private var activePosition: AVCaptureDevice.Position = .back
    private var activeDevice: AVCaptureDevice?
    private var configuredSingle = false
    private var configuredMulti = false

    override init() {
        super.init()
        singlePreviewLayer.session = singleSession
        singlePreviewLayer.videoGravity = .resizeAspectFill
        backPreviewLayer.videoGravity = .resizeAspectFill
        frontPreviewLayer.videoGravity = .resizeAspectFill
        requestCameraPermission()
    }

    private func requestCameraPermission() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            DispatchQueue.main.async {
                self.authorized = granted
                if granted {
                    self.statusMessage = ""
                    self.setMode(.photo)
                } else {
                    self.statusMessage = "Enable Camera access in Settings to use DualCam."
                }
            }
        }
    }

    func setMode(_ newMode: CameraMode) {
        DispatchQueue.main.async {
            self.mode = newMode
            self.isRecording = false
        }
        queue.async {
            self.singleSession.stopRunning()
            self.multiSession.stopRunning()

            if newMode == .dual {
                self.configureMultiCamera()
            } else {
                self.configureSingleCamera(for: newMode)
            }
        }
    }

    private func configureSingleCamera(for mode: CameraMode) {
        singleSession.beginConfiguration()
        singleSession.sessionPreset = mode == .video ? .high : .photo

        singleSession.inputs.forEach { singleSession.removeInput($0) }
        singleSession.outputs.forEach { singleSession.removeOutput($0) }

        guard let device = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: activePosition
        ), let videoInput = try? AVCaptureDeviceInput(device: device),
           singleSession.canAddInput(videoInput) else {
            singleSession.commitConfiguration()
            setStatus("The selected camera is unavailable.")
            return
        }

        singleSession.addInput(videoInput)
        activeDevice = device

        if singleSession.canAddOutput(singlePhotoOutput) {
            singleSession.addOutput(singlePhotoOutput)
            singlePhotoOutput.maxPhotoQualityPrioritization = .quality
        }

        if mode == .video {
            if singleSession.canAddOutput(movieOutput) {
                singleSession.addOutput(movieOutput)
            }

            if let microphone = AVCaptureDevice.default(for: .audio),
               let audioInput = try? AVCaptureDeviceInput(device: microphone),
               singleSession.canAddInput(audioInput) {
                singleSession.addInput(audioInput)
            }
        }

        singleSession.commitConfiguration()
        configuredSingle = true
        singleSession.startRunning()
        DispatchQueue.main.async { self.statusMessage = "" }
    }

    private func configureMultiCamera() {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            setStatus("Simultaneous front and rear capture is not supported on this device.")
            configureSingleCamera(for: .photo)
            return
        }

        multiSession.beginConfiguration()
        multiSession.connections.forEach { multiSession.removeConnection($0) }
        multiSession.inputs.forEach { multiSession.removeInput($0) }
        multiSession.outputs.forEach { multiSession.removeOutput($0) }

        guard
            let backDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
            let frontDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
            let backInput = try? AVCaptureDeviceInput(device: backDevice),
            let frontInput = try? AVCaptureDeviceInput(device: frontDevice),
            multiSession.canAddInput(backInput),
            multiSession.canAddInput(frontInput)
        else {
            multiSession.commitConfiguration()
            setStatus("Could not start both cameras. Try PHOTO mode instead.")
            return
        }

        multiSession.addInputWithNoConnections(backInput)
        multiSession.addInputWithNoConnections(frontInput)

        guard
            multiSession.canAddOutput(multiBackPhotoOutput),
            multiSession.canAddOutput(multiFrontPhotoOutput)
        else {
            multiSession.commitConfiguration()
            setStatus("Dual camera capture could not be configured.")
            return
        }

        multiSession.addOutputWithNoConnections(multiBackPhotoOutput)
        multiSession.addOutputWithNoConnections(multiFrontPhotoOutput)
        multiBackPhotoOutput.maxPhotoQualityPrioritization = .quality
        multiFrontPhotoOutput.maxPhotoQualityPrioritization = .quality

        guard
            let backPort = backInput.ports.first(where: { $0.mediaType == .video }),
            let frontPort = frontInput.ports.first(where: { $0.mediaType == .video })
        else {
            multiSession.commitConfiguration()
            setStatus("Camera video inputs are unavailable.")
            return
        }

        let backPhotoConnection = AVCaptureConnection(inputPorts: [backPort], output: multiBackPhotoOutput)
        let frontPhotoConnection = AVCaptureConnection(inputPorts: [frontPort], output: multiFrontPhotoOutput)
        let backPreviewConnection = AVCaptureConnection(inputPort: backPort, videoPreviewLayer: backPreviewLayer)
        let frontPreviewConnection = AVCaptureConnection(inputPort: frontPort, videoPreviewLayer: frontPreviewLayer)

        let connections = [backPhotoConnection, frontPhotoConnection, backPreviewConnection, frontPreviewConnection]
        for connection in connections {
            guard multiSession.canAddConnection(connection) else {
                multiSession.commitConfiguration()
                setStatus("Your iPhone could not connect both camera feeds.")
                return
            }
            multiSession.addConnection(connection)
        }

        multiSession.commitConfiguration()
        configuredMulti = true
        multiSession.startRunning()
        DispatchQueue.main.async { self.statusMessage = "" }
    }

    func switchCamera() {
        guard mode != .dual else {
            setStatus("DUAL mode shows both cameras at once.")
            return
        }
        activePosition = activePosition == .back ? .front : .back
        queue.async {
            self.singleSession.stopRunning()
            self.configureSingleCamera(for: self.mode)
        }
    }

    func takePhoto() {
        queue.async {
            if self.mode == .dual {
                guard self.multiSession.isRunning else { return }
                let backSettings = AVCapturePhotoSettings()
                let frontSettings = AVCapturePhotoSettings()
                self.multiBackPhotoOutput.capturePhoto(with: backSettings, delegate: self)
                self.multiFrontPhotoOutput.capturePhoto(with: frontSettings, delegate: self)
            } else {
                guard self.singleSession.isRunning else { return }
                let settings = AVCapturePhotoSettings()
                if self.flashEnabled && self.singlePhotoOutput.supportedFlashModes.contains(.on) {
                    settings.flashMode = .on
                }
                self.singlePhotoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    func toggleRecording() {
        queue.async {
            guard self.mode == .video else { return }
            if self.movieOutput.isRecording {
                self.movieOutput.stopRecording()
            } else if self.singleSession.isRunning {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("mov")
                self.movieOutput.startRecording(to: url, recordingDelegate: self)
                DispatchQueue.main.async { self.isRecording = true }
            }
        }
    }

    func toggleFlash() {
        DispatchQueue.main.async { self.flashEnabled.toggle() }
    }

    func setZoom(_ value: CGFloat) {
        queue.async {
            guard let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                let clamped = min(max(value, 1), device.activeFormat.videoMaxZoomFactor)
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.zoom = clamped }
            } catch {
                self.setStatus("Zoom is temporarily unavailable.")
            }
        }
    }

    private func savePhoto(_ data: Data) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.setStatus("Allow DualCam to add photos in Settings.")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { success, _ in
                self.setStatus(success ? "Saved to Photos" : "Could not save photo.")
            }
        }
    }

    private func setStatus(_ message: String) {
        DispatchQueue.main.async { self.statusMessage = message }
    }
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            setStatus("Photo capture failed.")
            return
        }
        savePhoto(data)
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        DispatchQueue.main.async { self.isRecording = false }
        guard error == nil else {
            setStatus("Video recording failed.")
            return
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.setStatus("Allow DualCam to add videos in Settings.")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outputFileURL)
            } completionHandler: { success, _ in
                self.setStatus(success ? "Video saved to Photos" : "Could not save video.")
            }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> PreviewContainer {
        let view = PreviewContainer()
        view.previewLayer = previewLayer
        return view
    }

    func updateUIView(_ uiView: PreviewContainer, context: Context) {
        uiView.previewLayer = previewLayer
    }
}

final class PreviewContainer: UIView {
    var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let previewLayer {
                layer.addSublayer(previewLayer)
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }
}

struct CameraView: View {
    @StateObject private var camera = CameraManager()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.authorized {
                CameraPreview(
                    previewLayer: camera.mode == .dual
                        ? camera.backPreviewLayer
                        : camera.singlePreviewLayer
                )
                .ignoresSafeArea()

                if camera.mode == .dual {
                    VStack {
                        HStack {
                            Spacer()
                            CameraPreview(previewLayer: camera.frontPreviewLayer)
                                .frame(width: 116, height: 164)
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.9), lineWidth: 2))
                                .padding(.trailing, 16)
                                .padding(.top, 70)
                        }
                        Spacer()
                    }
                }
            } else {
                Text(camera.statusMessage)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
            }

            VStack(spacing: 0) {
                topBar
                Spacer()
                if !camera.statusMessage.isEmpty && camera.authorized {
                    Text(camera.statusMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(.bottom, 12)
                }
                modePicker
                controls
            }
        }
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack {
            Button { camera.toggleFlash() } label: {
                Image(systemName: camera.flashEnabled ? "bolt.fill" : "bolt.slash")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(camera.flashEnabled ? .yellow : .white)
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Text("DUALCAM")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .tracking(3)
                .foregroundStyle(.white)
            Spacer()
            Button { camera.switchCamera() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private var modePicker: some View {
        HStack(spacing: 26) {
            ForEach(CameraMode.allCases) { mode in
                Button {
                    camera.setMode(mode)
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 12, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(camera.mode == mode ? .yellow : .white.opacity(0.8))
                }
            }
        }
        .padding(.bottom, 22)
    }

    private var controls: some View {
        HStack {
            Button { camera.setZoom(1) } label: {
                Image(systemName: "1.magnifyingglass")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
            }

            Spacer()

            Button {
                if camera.mode == .video {
                    camera.toggleRecording()
                } else {
                    camera.takePhoto()
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(camera.mode == .video && camera.isRecording ? .red : .white)
                        .frame(width: 68, height: 68)
                    Circle()
                        .stroke(.white, lineWidth: 4)
                        .frame(width: 82, height: 82)
                    if camera.mode == .video && camera.isRecording {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(.white)
                            .frame(width: 23, height: 23)
                    }
                }
            }

            Spacer()

            Button { camera.setZoom(2) } label: {
                Text("2×")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
            }
        }
        .padding(.horizontal, 34)
        .padding(.bottom, 34)
    }
}
