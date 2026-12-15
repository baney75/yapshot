import AppKit
import AVFoundation
import ShotateCore
import VideoToolbox

/// One instance per gesture. A late frame, grant or movie callback can only reach its own capture.
@MainActor
final class PhoneCapture: NSObject {
    private enum Phase { case connecting, starting, recording, cancelling, saving, finished }
    private var phase = Phase.connecting
    private var badge: NSStatusItem?
    private let camera = PhoneCamera()
    private let clipboard: NSPasteboard
    private let done: (String?) -> Void
    let video: Bool
    private var failure: String?

    init(video: Bool, clipboard: NSPasteboard = .general, done: @escaping (String?) -> Void) {
        self.video = video
        self.clipboard = clipboard
        self.done = done
    }

    func start(settings: Settings) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        badge = item
        item.button?.title = "Connecting to iPhone…"
        item.button?.target = self
        item.button?.action = #selector(stop)
        item.button?.toolTip = "Cancel iPhone capture"
        Task { [self] in
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : status == .authorized
            guard phase == .connecting else { return }
            guard allowed else { return finish(error: "Allow Yapshot in System Settings > Privacy & Security > Camera.") }
            camera.start(owner: self, folder: video ? settings.saveFolder : nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.startupExpired() }
        }
    }

    func startupExpired() {
        guard phase == .connecting || phase == .starting || phase == .cancelling else { return }
        finish(error: phase == .cancelling ? failure : "The iPhone camera did not respond. Lock your iPhone and try again.")
    }

    fileprivate func interrupted(_ reason: String) { failure = reason; stop() }

    // Claim the recording on main before issuing start. Stop and Quit must wait for its delegate.
    func beginMovie(_ start: () -> Void) {
        guard phase == .connecting else { return }
        phase = .starting
        start()
    }

    func recording() {
        if phase == .cancelling { return camera.stopMovie() }
        guard phase == .starting else { return }
        phase = .recording
        badge?.button?.title = "◼ Stop iPhone Video"
        badge?.button?.toolTip = "Stop recording and copy the video"
    }

    @objc func stop() {
        switch phase {
        case .connecting: finish(error: failure)
        case .starting:
            phase = .cancelling
            badge?.button?.title = "Cancelling…"
            camera.stopMovie()
        case .recording:
            phase = .saving
            badge?.button?.title = "Saving iPhone Video…"
            camera.stopMovie()
        case .saving, .cancelling, .finished: break
        }
    }

    func movieFinished(_ file: URL, error: Error?) {
        guard phase != .finished else { return }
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
        if let badge { NSStatusBar.system.removeStatusItem(badge) }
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
                if let folder {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let output = AVCaptureMovieFileOutput()
                    guard session.canAddOutput(output) else { return fail("Can't record video from this iPhone.") }
                    session.addOutput(output)
                    movie = output
                } else {
                    let output = AVCaptureVideoDataOutput()
                    guard session.canAddOutput(output) else { return fail("Can't capture a frame from this iPhone.") }
                    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    output.setSampleBufferDelegate(self, queue: Self.queue)
                    session.addOutput(output)
                }
                guard !cancellation.isCancelled else { return }
                session.startRunning()
                guard session.isRunning else { return fail("Can't start the iPhone camera.") }
                if let folder, let movie, !cancellation.isCancelled {
                    let temp = folder.appendingPathComponent(".\(UUID().uuidString).mov")
                    staging = temp
                    DispatchQueue.main.async {
                        self.owner?.beginMovie {
                            Self.queue.async { movie.startRecording(to: temp, recordingDelegate: self) }
                        }
                    }
                }
            } catch { fail(error.localizedDescription) }
        }
    }

    func stopMovie() { Self.queue.async { if self.movie?.isRecording == true { self.movie?.stopRecording() } } }

    func close(discard: Bool) {
        cancellation.cancel()
        Self.queue.async { [self] in
            if let disconnect { NotificationCenter.default.removeObserver(disconnect) }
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
        guard session != nil, let buffer = sampleBuffer.imageBuffer, let data = PhoneFrame.tiff(buffer) else { return }
        (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
        DispatchQueue.main.async { self.owner?.finish(.photo(data)) }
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
