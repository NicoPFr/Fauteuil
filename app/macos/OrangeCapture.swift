import AppKit
import AVFoundation
import CoreAudio
import ScreenCaptureKit
import SwiftUI

@MainActor
final class OrangeCapture: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording, finishing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var background = false
    @Published private(set) var savedFile: URL?
    @Published private(set) var notice: String?
    private var task: Task<Void, Never>?
    private var requestStop: (() -> Void)?

    func start(window: NSWindow?, background: Bool = false) {
        guard phase == .idle, #available(macOS 15, *) else { return }
        guard let window, window.windowNumber > 0, window.isVisible, !window.isMiniaturized else {
            notice = "Affiche la fenêtre Fauteuil pour lancer la capture."
            return
        }
        let session = OrangeWindowRecording()
        let windowID = CGWindowID(window.windowNumber)
        phase = .starting
        self.background = background
        savedFile = nil
        notice = nil
        requestStop = { session.stop() }
        task = Task {
            var restoreSound: (() -> Void)?
            defer {
                restoreSound?()
                self.background = false
                phase = .idle
                startedAt = nil
                task = nil
                requestStop = nil
            }
            do {
                let result = try await Self.record(windowID: windowID, session: session) {
                    guard self.phase == .starting else { return }
                    if background {
                        restoreSound = try OrangeOutputMute.begin()
                        window.orderBack(nil)
                    }
                    self.startedAt = .now
                    self.phase = .recording
                }
                savedFile = result.file
                if result.interrupted {
                    notice = notice ?? "Capture interrompue. La partie enregistrée est disponible."
                } else if !result.hasAudio {
                    notice = "Capture enregistrée sans piste audio."
                }
            } catch is CancellationError {
                // Stopping before the recording starts leaves no file.
            } catch {
                notice = Self.captureMessage(for: error)
            }
        }
    }

    func stop(notice: String? = nil) {
        guard phase == .starting || phase == .recording else { return }
        self.notice = notice
        phase = .finishing
        requestStop?()
    }

    func finish() async {
        stop()
        await task?.value
    }

    static func captureMessage(for error: Error) -> String {
        let failure = error as NSError
        if failure.domain == SCStreamErrorDomain {
            switch SCStreamError.Code(rawValue: failure.code) {
            case .userDeclined, .missingEntitlements:
                return "macOS a bloqué la capture. Vérifie l’accès de Fauteuil dans Réglages Système → Confidentialité et sécurité → Enregistrement de l’écran et de l’audio système."
            case .failedToStartAudioCapture:
                return "macOS n’a pas pu capter le son de Fauteuil. Vérifie que le programme est en lecture, puis réessaie."
            case .noWindowList, .noCaptureSource:
                return "macOS ne trouve plus la fenêtre Orange. Remets Fauteuil au premier plan et réessaie."
            default:
                break
            }
        }
        return (error as? LocalizedError)?.errorDescription
            ?? "L’enregistrement a échoué. " + failure.localizedDescription
    }

    fileprivate struct CaptureError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    @available(macOS 15, *)
    private static func record(windowID: CGWindowID, session: OrangeWindowRecording,
                               onStart: @escaping () throws -> Void) async throws -> (file: URL, interrupted: Bool, hasAudio: Bool) {
        let manager = FileManager.default
        let folder = try manager.url(for: .moviesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Fauteuil", isDirectory: true)
            .appendingPathComponent("TV d’Orange", isDirectory: true)
        let id = UUID().uuidString
        let staging = folder.appendingPathComponent(".capture-" + id, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("capture.mp4")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let date = formatter.string(from: .now)
        // Keep the Mac awake while another application is in front of Fauteuil.
        let process = ProcessInfo.processInfo
        let activity = process.beginActivity(options: .userInitiated, reason: "Capture TV d’Orange")
        defer { process.endActivity(activity) }
        var interruption: Error?
        var started = false
        do {
            try await session.record(windowID: windowID, to: temporary) {
                try onStart()
                started = true
            }
        } catch {
            guard started, !(error is CancellationError) else { throw error }
            interruption = error
        }
        guard started else { throw CancellationError() }
        let asset = AVURLAsset(url: temporary)
        guard manager.fileExists(atPath: temporary.path),
              let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else {
            if let interruption { throw interruption }
            throw CaptureError("Aucune image n’a pu être enregistrée dans cette capture.")
        }
        let file = folder.appendingPathComponent("Orange TV \(date) \(id.prefix(8)).mp4")
        let audioTracks = try? await asset.loadTracks(withMediaType: .audio)
        try manager.moveItem(at: temporary, to: file)
        return (file, interruption != nil, audioTracks?.isEmpty == false)
    }
}

@available(macOS 15, *)
@MainActor
private final class OrangeWindowRecording: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private enum RecordingError: LocalizedError {
        case windowUnavailable, startupTimedOut, finalizationTimedOut

        var errorDescription: String? {
            switch self {
            case .windowUnavailable: "La fenêtre Fauteuil est indisponible pour la capture."
            case .startupTimedOut: "macOS n’a reçu aucune image à enregistrer. Lance le programme dans Fauteuil et réessaie."
            case .finalizationTimedOut: "macOS n’a pas pu terminer la capture."
            }
        }
    }

    private let completion = AsyncThrowingStream<Void, Error>.makeStream()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var onStart: (() throws -> Void)?
    private var stopRequested = false
    private var streaming = false
    private var stopping: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var startupError: Error?

    func record(windowID: CGWindowID, to file: URL, onStart: @escaping () throws -> Void) async throws {
        let content = try await SCShareableContent.currentProcess
        if stopRequested { throw CancellationError() }
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw RecordingError.windowUnavailable }
        self.onStart = onStart
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        let scale = min(1, 1920 / max(1, width), 1080 / max(1, height))
        configuration.width = max(2, Int(width * scale) / 2 * 2)
        configuration.height = max(2, Int(height * scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.includeChildWindows = false
        configuration.showsCursor = false
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = false
        configuration.captureMicrophone = false
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = file
        settings.outputFileType = .mp4
        settings.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.output = output
        self.stream = stream
        defer {
            startupDeadline?.cancel()
            deadline?.cancel()
            self.stream = nil
            self.output = nil
            self.onStart = nil
        }
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        streaming = true
        if stopRequested {
            stop()
        } else if self.onStart != nil {
            startupDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, self.onStart != nil else { return }
                startupError = RecordingError.startupTimedOut
                stop()
            }
        }
        do {
            for try await _ in completion.stream {}
            if let startupError { throw startupError }
        } catch {
            stop()
            throw startupError ?? error
        }
    }

    func stop() {
        stopRequested = true
        startupDeadline?.cancel()
        guard streaming, stopping == nil, let stream else { return }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.completion.continuation.finish(throwing: RecordingError.finalizationTimedOut)
        }
        stopping = Task { [weak self] in
            do { try await stream.stopCapture() }
            catch { self?.completion.continuation.finish(throwing: error) }
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard let start = onStart, !stopRequested else { return }
            onStart = nil
            startupDeadline?.cancel()
            do { try start() }
            catch {
                startupError = error
                stop()
            }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in completion.continuation.finish() }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in completion.continuation.finish(throwing: error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in completion.continuation.finish(throwing: error) }
    }
}

// Hardware output mute is downstream of the app audio captured by ScreenCaptureKit.
private enum OrangeOutputMute {
    static func begin() throws -> () -> Void {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        let failure = OrangeCapture.CaptureError("La sortie audio active ne prend pas en charge le mode silencieux. Coupe la sortie du Mac, puis choisis « Enregistrer ».")
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &device) == noErr,
              device != kAudioObjectUnknown, let previous = read(device) else { throw failure }
        guard previous == 0 else { return {} }
        guard write(1, to: device) else { throw failure }
        return {
            // Preserve a manual unmute and never change a different output device.
            if read(device) == 1 { _ = write(previous, to: device) }
        }
    }

    private static func read(_ device: AudioObjectID) -> UInt32? {
        var address = muteAddress
        var state: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: state))
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &state) == noErr ? state : nil
    }

    private static func write(_ value: UInt32, to device: AudioObjectID) -> Bool {
        var address = muteAddress
        var state = value
        let size = UInt32(MemoryLayout.size(ofValue: state))
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &state) == noErr
    }

    private static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
