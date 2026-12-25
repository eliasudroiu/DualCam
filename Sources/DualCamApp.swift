import SwiftUI
import AVFoundation
import Photos
import UIKit
import Combine
import CoreImage
import CoreVideo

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

    private let cameraQueue = DispatchQueue(label: "com.dualcam.camera")
    private let mediaQueue = DispatchQueue(label: "com.dualcam.dual-recording")
    private let singlePhotoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let multiBackPhotoOutput = AVCapturePhotoOutput()
    private let multiFrontPhotoOutput = AVCapturePhotoOutput()
    private let dualBackVideoOutput = AVCaptureVideoDataOutput()
    private let dualFrontVideoOutput = AVCaptureVideoDataOutput()
    private let dualAudioOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext()

    private var activePosition: AVCaptureDevice.Position = .back
    private var activeDevice: AVCaptureDevice?
    private var dualWriter: AVAssetWriter?
    private var dualVideoInput: AVAssetWriterInput?
    private var dualAudioInput: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var dualRecordingURL: URL?
    private var writerStarted = false
    private var dualRecordingRequested = false
    private var lastVideoTime = CMTime.zero
    private var latestBackBuffer: CVPixelBuffer?
    private var latestFrontBuffer: CVPixelBuffer?

    override init() {
        super.init()
        singlePreviewLayer.session = singleSession
        singlePreviewLayer.videoGravity = .resizeAspectFill
        backPreviewLayer.videoGravity = .resizeAspectFill
        frontPreviewLayer.videoGravity = .resizeAspectFill
        dualBackVideoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        dualFrontVideoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        dualBackVideoOutput.alwaysDiscardsLateVideoFrames = true
        dualFrontVideoOutput.alwaysDiscardsLateVideoFrames = true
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
                    self.statusMessage = "Allow camera access in Settings to use DualCam."
                }
            }
        }
    }

    func setMode(_ newMode: CameraMode) {
        DispatchQueue.main.async {
            self.mode = newMode
            self.isRecording = false
        }
        cameraQueue.async {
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

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: activePosition),
              let videoInput = try? AVCaptureDeviceInput(device: device),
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
        singleSession.startRunning()
        DispatchQueue.main.async { self.statusMessage = "" }
    }

    private func configureMultiCamera() {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            setStatus("This iPhone does not support simultaneous camera capture.")
            return
        }

        multiSession.beginConfiguration()
        multiSession.sessionPreset = .inputPriority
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
            setStatus("Could not access both cameras.")
            return
        }

        multiSession.addInputWithNoConnections(backInput)
        multiSession.addInputWithNoConnections(frontInput)

        guard let backPort = backInput.ports.first(where: { $0.mediaType == .video }),
              let frontPort = frontInput.ports.first(where: { $0.mediaType == .video }) else {
            multiSession.commitConfiguration()
            setStatus("Camera video feeds are unavailable.")
            return
        }

        guard multiSession.canAddOutput(multiBackPhotoOutput),
              multiSession.canAddOutput(multiFrontPhotoOutput),
              multiSession.canAddOutput(dualBackVideoOutput),
              multiSession.canAddOutput(dualFrontVideoOutput) else {
            multiSession.commitConfiguration()
            setStatus("Your iPhone could not configure both camera feeds.")
            return
        }

        multiSession.addOutputWithNoConnections(multiBackPhotoOutput)
        multiSession.addOutputWithNoConnections(multiFrontPhotoOutput)
        multiSession.addOutputWithNoConnections(dualBackVideoOutput)
        multiSession.addOutputWithNoConnections(dualFrontVideoOutput)
        multiBackPhotoOutput.maxPhotoQualityPrioritization = .quality
        multiFrontPhotoOutput.maxPhotoQualityPrioritization = .quality

        let photoBack = AVCaptureConnection(inputPorts: [backPort], output: multiBackPhotoOutput)
        let photoFront = AVCaptureConnection(inputPorts: [frontPort], output: multiFrontPhotoOutput)
        let videoBack = AVCaptureConnection(inputPorts: [backPort], output: dualBackVideoOutput)
        let videoFront = AVCaptureConnection(inputPorts: [frontPort], output: dualFrontVideoOutput)
        let previewBack = AVCaptureConnection(inputPort: backPort, videoPreviewLayer: backPreviewLayer)
        let previewFront = AVCaptureConnection(inputPort: frontPort, videoPreviewLayer: frontPreviewLayer)

        for connection in [photoBack, photoFront, videoBack, videoFront, previewBack, previewFront] {
            guard multiSession.canAddConnection(connection) else {
                multiSession.commitConfiguration()
                setStatus("The iPhone could not connect both cameras.")
                return
            }
            multiSession.addConnection(connection)
        }

        guard let microphone = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: microphone),
              multiSession.canAddInput(audioInput),
              multiSession.canAddOutput(dualAudioOutput) else {
            multiSession.commitConfiguration()
            setStatus("Microphone access is required for dual video.")
            return
        }

        multiSession.addInputWithNoConnections(audioInput)
        multiSession.addOutputWithNoConnections(dualAudioOutput)
        if let audioPort = audioInput.ports.first(where: { $0.mediaType == .audio }) {
            let audioConnection = AVCaptureConnection(inputPorts: [audioPort], output: dualAudioOutput)
            if multiSession.canAddConnection(audioConnection) {
                multiSession.addConnection(audioConnection)
            }
        }

        dualBackVideoOutput.setSampleBufferDelegate(self, queue: mediaQueue)
        dualFrontVideoOutput.setSampleBufferDelegate(self, queue: mediaQueue)
        dualAudioOutput.setSampleBufferDelegate(self, queue: mediaQueue)

        multiSession.commitConfiguration()
        multiSession.startRunning()
        DispatchQueue.main.async { self.statusMessage = "" }
    }

    func switchCamera() {
        guard mode != .dual else {
            setStatus("DUAL mode is showing both cameras.")
            return
        }
        activePosition = activePosition == .back ? .front : .back
        cameraQueue.async {
            self.singleSession.stopRunning()
            self.configureSingleCamera(for: self.mode)
        }
    }

    func takePhoto() {
        cameraQueue.async {
            if self.mode == .dual {
                guard self.multiSession.isRunning else { return }
                self.multiBackPhotoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
                self.multiFrontPhotoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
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
        if mode == .dual {
            mediaQueue.async {
                if self.dualRecordingRequested {
                    self.finishDualRecording()
                } else {
                    self.beginDualRecording()
                }
            }
            return
        }

        cameraQueue.async {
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

    private func beginDualRecording() {
        guard multiSession.isRunning else {
            setStatus("Wait for both cameras to start.")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DualCam-\(UUID().uuidString).mp4")
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 1280,
                AVVideoHeightKey: 720
            ]
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            videoInput.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: 1280,
                    kCVPixelBufferHeightKey as String: 720,
                    kCVPixelBufferCGImageCompatibilityKey as String: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
                ]
            )
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128000
            ]
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = true

            guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
                setStatus("Could not prepare the dual video file.")
                return
            }
            writer.add(videoInput)
            writer.add(audioInput)
            guard writer.startWriting() else {
                setStatus(writer.error?.localizedDescription ?? "Could not start recording.")
                return
            }

            dualWriter = writer
            dualVideoInput = videoInput
            dualAudioInput = audioInput
            pixelAdaptor = adaptor
            dualRecordingURL = url
            writerStarted = false
            dualRecordingRequested = true
            DispatchQueue.main.async {
                self.isRecording = true
                self.statusMessage = "DUAL RECORDING"
            }
        } catch {
            setStatus("Could not create the video: \(error.localizedDescription)")
        }
    }

    private func finishDualRecording() {
        guard dualRecordingRequested else { return }
        dualRecordingRequested = false
        guard let writer = dualWriter,
              let videoInput = dualVideoInput,
              let audioInput = dualAudioInput,
              let url = dualRecordingURL else {
            clearWriter()
            return
        }
        videoInput.markAsFinished()
        audioInput.markAsFinished()
        writer.finishWriting {
            if writer.status == .completed {
                self.saveVideo(at: url)
            } else {
                self.setStatus(writer.error?.localizedDescription ?? "Dual recording could not be completed.")
            }
            self.clearWriter()
        }
        DispatchQueue.main.async { self.isRecording = false }
    }

    private func clearWriter() {
        dualWriter = nil
        dualVideoInput = nil
        dualAudioInput = nil
        pixelAdaptor = nil
        dualRecordingURL = nil
        writerStarted = false
        lastVideoTime = .zero
        DispatchQueue.main.async { self.isRecording = false }
    }

    private func compositeFrame(back: CVPixelBuffer, front: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool = pixelAdaptor?.pixelBufferPool else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let output else { return nil }

        let canvas = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let rear = CIImage(cvPixelBuffer: back)
        let rearScale = max(1280 / rear.extent.width, 720 / rear.extent.height)
        let rearImage = rear.transformed(by: CGAffineTransform(scaleX: rearScale, y: rearScale))
            .cropped(to: canvas)

        let selfie = CIImage(cvPixelBuffer: front)
        let inset = CGRect(x: 920, y: 32, width: 320, height: 426)
        let selfieScale = max(inset.width / selfie.extent.width, inset.height / selfie.extent.height)
        let selfieImage = selfie.transformed(by: CGAffineTransform(scaleX: selfieScale, y: selfieScale))
            .cropped(to: CGRect(x: 0, y: 0, width: inset.width, height: inset.height))
            .transformed(by: CGAffineTransform(translationX: inset.minX, y: inset.minY))
        let composed = selfieImage.composited(over: rearImage).cropped(to: canvas)
        ciContext.render(composed, to: output, bounds: canvas, colorSpace: CGColorSpaceCreateDeviceRGB())
        return output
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

    private func saveVideo(at url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.setStatus("Allow DualCam to add videos in Settings.")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { success, error in
                self.setStatus(success ? "Dual video saved to Photos" : (error?.localizedDescription ?? "Could not save video."))
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func setStatus(_ message: String) {
        DispatchQueue.main.async { self.statusMessage = message }
    }

    func toggleFlash() {
        DispatchQueue.main.async { self.flashEnabled.toggle() }
    }

    func setZoom(_ value: CGFloat) {
        cameraQueue.async {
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
        saveVideo(at: outputFileURL)
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard dualRecordingRequested, let writer = dualWriter,
              writer.status == .writing else { return }

        if output === dualBackVideoOutput {
            guard let backBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            // Keep the latest front frame so the two camera feeds can be composited into one movie.
            latestBackBuffer = backBuffer
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !writerStarted {
                writer.startSession(atSourceTime: time)
                writerStarted = true
            }
            guard let frontBuffer = latestFrontBuffer,
                  let videoInput = dualVideoInput,
                  videoInput.isReadyForMoreMediaData,
                  let pixelBuffer = compositeFrame(back: backBuffer, front: frontBuffer) else { return }
            if time >= lastVideoTime {
                pixelAdaptor?.append(pixelBuffer, withPresentationTime: time)
                lastVideoTime = time
            }
        } else if output === dualFrontVideoOutput {
            latestFrontBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        } else if output === dualAudioOutput, writerStarted,
                  let audioInput = dualAudioInput,
                  audioInput.isReadyForMoreMediaData {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if time >= lastVideoTime {
                audioInput.append(sampleBuffer)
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
    @State private var selectedZoom: CGFloat = 1
    @State private var showControls = true

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                if camera.authorized {
                    CameraPreview(previewLayer: camera.mode == .dual ? camera.backPreviewLayer : camera.singlePreviewLayer)
                        .ignoresSafeArea()

                    if camera.mode == .dual {
                        VStack {
                            HStack {
                                Spacer()
                                CameraPreview(previewLayer: camera.frontPreviewLayer)
                                    .frame(width: min(geometry.size.width * 0.29, 128),
                                           height: min(geometry.size.width * 0.39, 174))
                                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                                            .stroke(.white.opacity(0.9), lineWidth: 1.5)
                                    }
                                    .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
                                    .padding(.trailing, 18)
                                    .padding(.top, 76)
                            }
                            Spacer()
                        }
                    }
                } else {
                    ContentUnavailableView("Camera Access Needed",
                                           systemImage: "camera.fill",
                                           description: Text(camera.statusMessage))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 20)

                    if !camera.statusMessage.isEmpty && camera.authorized {
                        Text(camera.statusMessage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 14)
                    }

                    zoomPicker
                    modePicker
                    shutterPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
        .statusBarHidden()
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            cameraTool(icon: camera.flashEnabled ? "bolt.fill" : "bolt.slash",
                       active: camera.flashEnabled) {
                camera.toggleFlash()
            }
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "circle.hexagongrid.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("DUALCAM")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(2.2)
                    .foregroundStyle(.white)
            }
            Spacer()
            cameraTool(icon: "arrow.triangle.2.circlepath.camera") {
                camera.switchCamera()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func cameraTool(icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(active ? .yellow : .white)
                .frame(width: 42, height: 42)
                .background(.black.opacity(0.22), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var zoomPicker: some View {
        HStack(spacing: 5) {
            zoomButton("0.5×", value: 0.5)
            zoomButton("1×", value: 1)
            zoomButton("2×", value: 2)
            zoomButton("3×", value: 3)
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
        .padding(.bottom, 18)
    }

    private func zoomButton(_ title: String, value: CGFloat) -> some View {
        Button {
            selectedZoom = value
            camera.setZoom(value)
        } label: {
            Text(title)
                .font(.system(size: selectedZoom == value ? 14 : 12,
                              weight: selectedZoom == value ? .bold : .medium,
                              design: .rounded))
                .foregroundStyle(selectedZoom == value ? .black : .white)
                .frame(width: 48, height: 34)
                .background {
                    if selectedZoom == value {
                        Circle().fill(.yellow).frame(width: 38, height: 38)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(CameraMode.allCases) { mode in
                Button {
                    camera.setMode(mode)
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 12, weight: .bold))
                        .tracking(1.1)
                        .foregroundStyle(camera.mode == mode ? .yellow : .white.opacity(0.72))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 17)
    }

    private var shutterPanel: some View {
        HStack(alignment: .center) {
            Button {} label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(.white.opacity(0.14))
                        .frame(width: 48, height: 48)
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            Button {
                if camera.mode == .photo {
                    camera.takePhoto()
                } else {
                    camera.toggleRecording()
                }
            } label: {
                ZStack {
                    Circle()
                        .stroke(.white, lineWidth: 4)
                        .frame(width: 82, height: 82)
                    Circle()
                        .fill(camera.isRecording ? .red : .white)
                        .frame(width: camera.isRecording ? 31 : 66,
                               height: camera.isRecording ? 31 : 66)
                        .clipShape(RoundedRectangle(cornerRadius: camera.isRecording ? 7 : 40,
                                                    style: .continuous))
                }
                .frame(width: 88, height: 88)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            Button { camera.switchCamera() } label: {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.14))
                        .frame(width: 48, height: 48)
                    Image(systemName: "camera.rotate")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.top, 7)
        .padding(.bottom, 30)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.78)],
                                   startPoint: .top, endPoint: .bottom))
    }
}
