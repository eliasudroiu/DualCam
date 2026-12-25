
import SwiftUI
import AVFoundation
import Photos

@main
struct DualCamApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
                .preferredColorScheme(.dark)
        }
    }
}

enum CameraMode: String, CaseIterable {
    case video = "VIDEO"
    case photo = "PHOTO"
    case portrait = "PORTRAIT"
    case dual = "DUAL"
}

final class CameraManager: NSObject, ObservableObject {
    @Published var authorized = false
    @Published var recording = false
    @Published var mode: CameraMode = .photo

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var currentPosition: AVCaptureDevice.Position = .back

    override init() {
        super.init()
        checkPermissions()
    }

    private func checkPermissions() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                self.authorized = granted
                if granted {
                    self.configure()
                }
            }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .high

        if let device = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: currentPosition
        ), let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }

        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        session.commitConfiguration()

        DispatchQueue.global(qos: .userInitiated).async {
            self.session.startRunning()
        }
    }

    func switchCamera() {
        session.beginConfiguration()

        for input in session.inputs {
            session.removeInput(input)
        }

        currentPosition = currentPosition == .back ? .front : .back

        if let device = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: currentPosition
        ), let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }

        session.commitConfiguration()
    }

    func takePhoto() {
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func toggleRecording() {
        if movieOutput.isRecording {
            movieOutput.stopRecording()
        } else {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".mov")
            movieOutput.startRecording(to: url, recordingDelegate: self)
        }
        recording = movieOutput.isRecording
    }
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else { return }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
        }
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(
                    atFileURL: outputFileURL
                )
            }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer.session = session
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}

struct CameraView: View {
    @StateObject private var camera = CameraManager()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.authorized {
                CameraPreview(session: camera.session)
                    .ignoresSafeArea()
            } else {
                Text("Allow DualCam to access your camera")
                    .foregroundStyle(.white)
            }

            VStack {
                HStack {
                    Text("⚡")
                    Spacer()
                    Text("DUALCAM")
                        .font(.headline)
                        .tracking(3)
                    Spacer()
                    Image(systemName: "gearshape")
                }
                .font(.title2)
                .foregroundStyle(.white)
                .padding()

                Spacer()

                HStack(spacing: 18) {
                    ForEach(CameraMode.allCases, id: \.self) { mode in
                        Button {
                            camera.mode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.caption.bold())
                                .foregroundStyle(
                                    camera.mode == mode ? .yellow : .white
                                )
                        }
                    }
                }
                .padding(.bottom, 25)

                HStack {
                    Button {
                        camera.switchCamera()
                    } label: {
                        Image(systemName: "camera.rotate")
                            .font(.title2)
                    }

                    Spacer()

                    Button {
                        if camera.mode == .video {
                            camera.toggleRecording()
                        } else if camera.mode == .photo {
                            camera.takePhoto()
                        }
                    } label: {
                        Circle()
                            .fill(camera.recording ? .red : .white)
                            .frame(width: 68, height: 68)
                            .padding(5)
                            .overlay(Circle().stroke(.white, lineWidth: 3))
                    }

                    Spacer()

                    Image(systemName: "photo.on.rectangle")
                        .font(.title2)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 35)
                .padding(.bottom, 30)
            }
        }
    }
}
