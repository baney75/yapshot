import AppKit
import AVFoundation
import ShotateCore
import VideoToolbox

/// One instance per gesture. A late frame, grant or movie callback can only reach its own capture.
@MainActor
final class PhoneCapture: NSObject {
    private enum Phase { case connecting, preview, taking, starting, recording, cancelling, saving, finished }
    private var phase = Phase.connecting
    private var panel: PhonePreview?
    private var take: (() -> Void)?
    private let camera = PhoneCamera()
    private let clipboard: NSPasteboard
    private let done: (String?) -> Void
    let video: Bool
    var isRecording: Bool { phase == .recording }
    private var failure: String?

    init(video: Bool, clipboard: NSPasteboard = .general, done: @escaping (String?) -> Void) {
        self.video = video
        self.clipboard = clipboard
        self.done = done
    }

    func makePanel() -> PhonePreview {
        let window = PhonePreview(self)
        panel = window
        return window
    }

    func start(settings: Settings) {
        _ = makePanel()
        present()
        Task { [self] in
            guard phase == .connecting else { return }
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : status == .authorized
            guard phase == .connecting else { return }
            guard allowed else { return finish(error: "Allow Yapshot in System Settings > Privacy & Security > Camera.") }
            camera.start(owner: self, folder: video ? settings.saveFolder : nil)
            deadline()
        }
    }

    func present() {
        panel?.makeKeyAndOrderFront(nil)
    }

    private func deadline() {
        let expected = phase
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.phase == expected || (expected == .starting && self.phase == .cancelling) else { return }
            self.startupExpired()
        }
    }

    func startupExpired() {
        guard [.connecting, .taking, .starting, .cancelling].contains(phase) else { return }
        finish(error: phase == .cancelling ? failure : "The iPhone camera did not respond. Lock your iPhone and try again.")
    }

    fileprivate func interrupted(_ reason: String) { failure = reason; stop() }

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        guard phase == .connecting else { return }
        panel?.show(layer)
    }

    func ready(take: @escaping () -> Void) {
        guard phase == .connecting else { return }
        phase = .preview
        self.take = take
        panel?.ready()
    }

    func confirm() {
        guard phase == .preview, let take else { return }
        self.take = nil
        phase = video ? .starting : .taking
        panel?.busy(video ? "Starting recording…" : "Taking photo…")
        deadline()
        take()
    }

    func photoTaken(_ data: Data) {
        guard phase == .taking else { return }
        finish(.photo(data))
    }

    func recording() {
        if phase == .cancelling { return camera.stopMovie() }
        guard phase == .starting else { return }
        phase = .recording
        panel?.recording()
    }

    @objc func stop() {
        switch phase {
        case .connecting, .preview, .taking: finish(error: failure)
        case .starting:
            phase = .cancelling
            panel?.busy("Cancelling…")
            camera.stopMovie()
        case .recording:
            phase = .saving
            panel?.busy("Saving iPhone video…")
            camera.stopMovie()
        case .saving, .cancelling, .finished: break
        }
    }

    func movieFinished(_ file: URL, error: Error?) {
        guard video, [.starting, .recording, .saving, .cancelling].contains(phase) else { return }
        do {
            if phase == .cancelling {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return finish(error: failure)
            }
            let reason = failure ?? error?.localizedDescription
            if let reason, !FileManager.default.fileExists(atPath: file.path) { return finish(error: reason) }
            let url = Settings(saveFolder: file.deletingLastPathComponent()).newPhoneVideoURL()
            try FileManager.default.moveItem(at: file, to: url)
            finish(.movie(url), error: reason.map { "\($0) Check the partial video at \(url.path)." })
        } catch { finish(error: "\(error.localizedDescription) Check \(file.path).") }
    }

    enum Result { case photo(Data), movie(URL) }

    func finish(_ result: Result? = nil, error: String? = nil) {
        guard phase != .finished else { return }
        camera.close(discard: phase == .starting || phase == .cancelling)
        phase = .finished
        take = nil
        panel?.close()
        panel = nil
        var message = error
        if let result, error == nil {
            clipboard.clearContents()
            switch result {
            case .photo(let data):
                if !clipboard.setData(data, forType: .tiff) { message = "Couldn't copy the iPhone photo." }
            case .movie(let url):
                if !clipboard.writeObjects([url as NSURL]) { message = "Couldn't copy the video saved at \(url.path)." }
            }
        }
        done(message)
    }
}

/// Serialize AVFoundation startup and teardown across gestures, without delaying the clipboard.
private final class PhoneCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureFileOutputRecordingDelegate {
    private static let queue = DispatchQueue(label: "com.baney.yapshot.phone", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var movie: AVCaptureMovieFileOutput?
    private weak var owner: PhoneCapture?
    private let cancellation = Progress(totalUnitCount: 1)
    private var disconnect: NSObjectProtocol?
    private var staging: URL?
    private var firstFrame: (() -> Void)?
    private var takingPhoto = false

    func start(owner: PhoneCapture, folder: URL?) {
        self.owner = owner
        Self.queue.async { [self] in
            guard !cancellation.isCancelled else { return }
            let types: [AVCaptureDevice.DeviceType]
            if #available(macOS 14, *) { types = [.continuityCamera] }
            else { types = [.builtInWideAngleCamera, .externalUnknown] }
            let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
            guard let phone = devices.devices.first(where: { $0.isContinuityCamera && $0.isConnected }) else {
                return fail("Lock your iPhone and keep it nearby with Continuity Camera on, or connect it by USB.")
            }
            do {
                disconnect = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                                                     object: phone, queue: .main) { [weak self] _ in
                    self?.fail("The iPhone disconnected. Reconnect it and try again.")
                }
                let input = try AVCaptureDeviceInput(device: phone)
                let session = AVCaptureSession()
                self.session = session
                guard session.canAddInput(input) else { return fail("The iPhone camera is busy.") }
                session.addInput(input)
                if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
                let frames = AVCaptureVideoDataOutput()
                if folder != nil {
                    let output = AVCaptureMovieFileOutput()
                    guard session.canAddOutput(output) else { return fail("Can't record video from this iPhone.") }
                    session.addOutput(output)
                    movie = output
                }
                guard session.canAddOutput(frames) else { return fail("Can't preview frames from this iPhone.") }
                if folder == nil {
                    frames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                }
                session.addOutput(frames)
                guard !cancellation.isCancelled else { return }
                let layer = AVCaptureVideoPreviewLayer(session: session)
                guard layer.connection != nil else { return fail("Can't preview this iPhone camera.") }
                DispatchQueue.main.async { self.owner?.attach(layer) }
                // macOS lacks AVCaptureVideoPreviewLayer.isPreviewing. Wait for actual video,
                // then detach the observer until the user asks for a fresh photo.
                firstFrame = { [weak self] in
                    DispatchQueue.main.async { [weak self] in
                        self?.owner?.ready { [weak self] in self?.capture(folder: folder, frames: frames) }
                    }
                }
                frames.setSampleBufferDelegate(self, queue: Self.queue)
                session.startRunning()
                guard session.isRunning else { return fail("Can't start the iPhone camera.") }
            } catch { fail(error.localizedDescription) }
        }
    }

    private func capture(folder: URL?, frames: AVCaptureVideoDataOutput) {
        Self.queue.async { [self] in
            guard !cancellation.isCancelled else { return }
            guard let folder, let movie else {
                takingPhoto = true
                frames.setSampleBufferDelegate(self, queue: Self.queue)
                return
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let temp = folder.appendingPathComponent(".\(UUID().uuidString).mov")
                staging = temp
                if !cancellation.isCancelled { movie.startRecording(to: temp, recordingDelegate: self) }
            } catch {
                DispatchQueue.main.async { self.owner?.finish(error: error.localizedDescription) }
            }
        }
    }

    func stopMovie() { Self.queue.async { if self.movie?.isRecording == true { self.movie?.stopRecording() } } }

    func close(discard: Bool) {
        cancellation.cancel()
        Self.queue.async { [self] in
            if let disconnect { NotificationCenter.default.removeObserver(disconnect) }
            firstFrame = nil
            session?.stopRunning()
            if discard, let staging { Self.discard(staging) }
            session = nil
            movie = nil
        }
    }

    private static func discard(_ file: URL) {
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile { return }
        catch { NSLog("Yapshot couldn't remove a cancelled video: %@", error.localizedDescription) }
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async { self.owner?.interrupted(message) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !cancellation.isCancelled, let buffer = sampleBuffer.imageBuffer else { return }
        if let firstFrame {
            self.firstFrame = nil
            (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
            firstFrame()
            return
        }
        guard takingPhoto, let data = PhoneFrame.tiff(buffer) else { return }
        takingPhoto = false
        (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
        DispatchQueue.main.async { self.owner?.photoTaken(data) }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.owner?.recording() }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            if self.cancellation.isCancelled { Self.discard(url) }
            else { self.owner?.movieFinished(url, error: error) }
        }
    }
}

enum PhoneFrame {
    static func tiff(_ buffer: CVPixelBuffer) -> Data? {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:])
    }
}
