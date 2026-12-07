import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor
final class OrangeCapture: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording, finishing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var savedFile: URL?
    @Published private(set) var notice: String?
    private var task: Task<Void, Never>?
    private var requestStop: (() -> Void)?

    func start(window: NSWindow?) {
        guard phase == .idle, #available(macOS 15, *) else { return }
        guard let window, window.windowNumber > 0, window.occlusionState.contains(.visible) else {
            notice = "Affiche la fenêtre Fauteuil pour lancer la capture."
            return
        }
        let session = OrangeWindowRecording()
        let windowID = CGWindowID(window.windowNumber)
        phase = .starting
        savedFile = nil
        notice = nil
        requestStop = { session.stop() }
        task = Task {
            defer {
                phase = .idle
                startedAt = nil
                task = nil
                requestStop = nil
            }
            do {
                let result = try await Self.record(windowID: windowID, session: session) {
                    guard self.phase == .starting else { return }
                    self.startedAt = .now
                    self.phase = .recording
                }
                savedFile = result.file
                if result.interrupted { notice = "Capture interrompue. La partie enregistrée est disponible." }
            } catch is CancellationError {
                // Stopping before the recording starts leaves no file.
            } catch {
                notice = (error as? LocalizedError)?.errorDescription ?? "La capture vidéo n’a pas pu être enregistrée."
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

    private struct CaptureError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    @available(macOS 15, *)
    private static func record(windowID: CGWindowID, session: OrangeWindowRecording,
                               onStart: @escaping () -> Void) async throws -> (file: URL, interrupted: Bool) {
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
        do { try await session.record(windowID: windowID, to: temporary, onStart: onStart) }
        catch { interruption = error }
        let asset = AVURLAsset(url: temporary)
        guard manager.fileExists(atPath: temporary.path),
              let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else {
            if let interruption { throw interruption }
            throw CaptureError("Aucune image n’a pu être enregistrée dans cette capture.")
        }
        let file = folder.appendingPathComponent("Orange TV \(date) \(id.prefix(8)).mp4")
        try manager.moveItem(at: temporary, to: file)
        return (file, interruption != nil)
    }
}

@available(macOS 15, *)
@MainActor
private final class OrangeWindowRecording: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private enum RecordingError: LocalizedError {
        case windowUnavailable, finalizationTimedOut

        var errorDescription: String? {
            switch self {
            case .windowUnavailable: "La fenêtre Fauteuil est indisponible pour la capture."
            case .finalizationTimedOut: "macOS n’a pas pu terminer la capture."
            }
        }
    }

    private let completion = AsyncThrowingStream<Void, Error>.makeStream()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var onStart: (() -> Void)?
    private var stopRequested = false
    private var streaming = false
    private var stopping: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    func record(windowID: CGWindowID, to file: URL, onStart: @escaping () -> Void) async throws {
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
        configuration.includeChildWindows = false
        configuration.showsCursor = false
        configuration.capturesAudio = true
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
            deadline?.cancel()
            self.stream = nil
            self.output = nil
            self.onStart = nil
        }
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        streaming = true
        if stopRequested { stop() }
        do {
            for try await _ in completion.stream {}
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        stopRequested = true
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
        Task { @MainActor in onStart?() }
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
