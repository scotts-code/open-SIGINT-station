// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// The controller needs only Observation, so it also builds (and is type-checked)
// on Linux; the SwiftUI views in this module are Apple-only.
#if canImport(Observation)
import Foundation
import Observation
import SIGINTAnalysis
import SIGINTCore
import SIGINTSources

/// Spectrum settings the user can change while playback runs.
public struct SpectrumSettings: Equatable, Sendable {
    public var fftSize = 4096
    public var window: SpectrumWindow = .blackmanHarris
    /// Averaging factor; 1 is off.
    public var averaging: Float = 0.3
    public init() {}
}

/// Opens a recording, plays it through a `FileSource` and turns the samples
/// into a spectrum for display. UI state lives on the main actor; the signal
/// processing runs on a background task.
@MainActor
@Observable
public final class PlaybackController {
    public private(set) var source: FileSource?
    public private(set) var spectrum: [Float] = []
    public private(set) var isPlaying = false
    public private(set) var progress: Double = 0
    public private(set) var errorMessage: String?
    public private(set) var displayedCenterFrequency: Double?

    public var settings = SpectrumSettings() {
        didSet { settingsBox.value = settings }
    }

    public var loops = true {
        didSet { source?.loops = loops }
    }

    public var speed = 1.0 {
        didSet { source?.speed = speed }
    }

    @ObservationIgnored private let settingsBox = LockedBox(SpectrumSettings())
    @ObservationIgnored private var processingTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    /// A file picked on iOS or in a sandbox stays readable only while this is held.
    @ObservationIgnored private var securityScopedURL: URL?

    public init() {}

    public var recording: SigMFRecording? { source?.recording }

    // MARK: Opening

    public func open(url: URL) {
        close()
        #if canImport(Darwin)
        if url.startAccessingSecurityScopedResource() { securityScopedURL = url }
        #endif
        do {
            let source = try FileSource(url: url)
            source.loops = loops
            source.speed = speed
            self.source = source
            displayedCenterFrequency = source.info.centerFrequency
            errorMessage = nil
            start(source)
            source.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func close() {
        processingTask?.cancel()
        statusTask?.cancel()
        source?.stop()
        source = nil
        spectrum = []
        isPlaying = false
        progress = 0
        #if canImport(Darwin)
        securityScopedURL?.stopAccessingSecurityScopedResource()
        #endif
        securityScopedURL = nil
    }

    // MARK: Transport

    public func togglePlayback() {
        guard let source else { return }
        if source.status.isPlaying { source.pause() } else { source.play() }
        refreshStatus()
    }

    public func seek(toFraction fraction: Double) {
        source?.seek(toFraction: fraction)
        refreshStatus()
    }

    // MARK: Processing

    private func start(_ source: FileSource) {
        let stream = source.makeBlockStream()
        let settingsBox = self.settingsBox
        settingsBox.value = settings

        processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            var current = settingsBox.value
            var analyzer = SpectrumAnalyzer(size: current.fftSize, window: current.window)
            analyzer?.averaging = current.averaging
            var lastPublish = ContinuousClock.now
            let publishInterval = Duration.milliseconds(33)  // about 30 frames per second

            for await block in stream {
                let latest = settingsBox.value
                if latest != current {
                    if latest.fftSize != current.fftSize || latest.window != current.window {
                        analyzer = SpectrumAnalyzer(size: latest.fftSize, window: latest.window)
                    }
                    analyzer?.averaging = latest.averaging
                    current = latest
                }
                guard let result = analyzer?.process(block.samples) else { continue }
                let now = ContinuousClock.now
                guard now - lastPublish >= publishInterval else { continue }
                lastPublish = now
                let center = block.centerFrequency
                await self?.publish(spectrum: result, centerFrequency: center)
            }
        }

        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshStatus()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func publish(spectrum: [Float], centerFrequency: Double?) {
        self.spectrum = spectrum
        displayedCenterFrequency = centerFrequency
    }

    private func refreshStatus() {
        guard let source else { return }
        let status = source.status
        if isPlaying != status.isPlaying { isPlaying = status.isPlaying }
        let count = max(source.recording.sampleCount, 1)
        let newProgress = Double(status.position) / Double(count)
        if abs(newProgress - progress) > 1e-4 { progress = newProgress }
        if errorMessage != status.errorMessage, let message = status.errorMessage { errorMessage = message }
    }
}

/// A value shared between the main actor and a background task.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

#endif
