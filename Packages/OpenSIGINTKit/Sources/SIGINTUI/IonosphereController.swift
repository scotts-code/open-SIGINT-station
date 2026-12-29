// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Needs only Observation, so it builds and is tested on Linux; the views
// are Apple-only (IonosphereViews.swift).
#if canImport(Observation)
import Foundation
import Observation
import SIGINTIonosphere

/// One GNSS observation file open in the Ionosphere window.
public struct IonosphereFile: Identifiable, Sendable {
    public let id: UUID
    public var name: String
    var url: URL
    public var observations: GNSSObservations
    public var result: TECResult
}

/// The Ionosphere window's files and choices. Everything stays in memory:
/// observation files give the station's position away, so the app keeps no
/// copy, no list of recent files and no name in the event log.
@MainActor
@Observable
public final class IonosphereController {
    public private(set) var files: [IonosphereFile] = []
    public var selectedFileID: UUID? {
        didSet { if selectedFileID != oldValue { selectedSatellite = nil } }
    }
    /// The satellite drawn in front, by name such as G18.
    public var selectedSatellite: String?
    public var plot = IonospherePlotKind.tec
    /// Vertical ranges set by hand, by plot. Without one the axis fits the
    /// data; the same range on two files makes them comparable.
    public var fullScales: [IonospherePlotKind: Double] = [:]
    /// Weaker signals are left out of ROTI, in dB-Hz.
    public var minimumSignal = 38.0 {
        didSet { if minimumSignal != oldValue { analyzeAgain() } }
    }
    /// Files still being read.
    public private(set) var reading = 0
    public var problem: String?

    @ObservationIgnored private var analysis: Task<Void, Never>?

    public init() {}

    public var selectedFile: IonosphereFile? { files.first { $0.id == selectedFileID } }

    // MARK: Files

    /// Reads and analyzes files away from the main thread. A file that is
    /// already open is shown again rather than read twice.
    public func open(_ urls: [URL]) async {
        problem = nil
        var problems: [String] = []
        for url in urls {
            if let open = files.first(where: { $0.url == url }) {
                selectedFileID = open.id
                continue
            }
            reading += 1
            let minimum = minimumSignal
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<IonosphereFile, any Error> in
                // Files picked on an iPad need this before they can be read.
                #if canImport(Darwin)
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                #endif
                return Result {
                    let observations = try RINEXReader.read(contentsOf: url)
                    let result = TECAnalyzer(minimumSignal: minimum).analyze(observations)
                    return IonosphereFile(id: UUID(), name: url.lastPathComponent, url: url, observations: observations, result: result)
                }
            }.value
            reading -= 1
            switch outcome {
            case .success(let file):
                // The same file may have been opened twice at once.
                if let open = files.first(where: { $0.url == url }) {
                    selectedFileID = open.id
                    continue
                }
                files.append(file)
                selectedFileID = file.id
                if minimum != minimumSignal { analyzeAgain() }
            case .failure(let error):
                problems.append(url.lastPathComponent + ": " + error.localizedDescription)
            }
        }
        if !problems.isEmpty { problem = problems.joined(separator: "\n") }
    }

    public func close(_ id: UUID) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        files.remove(at: index)
        if selectedFileID == id { selectedFileID = files.isEmpty ? nil : files[min(index, files.count - 1)].id }
    }

    /// Works the results out again after a short pause, so that dragging the
    /// slider doesn't queue up work.
    private func analyzeAgain() {
        analysis?.cancel()
        let analyzer = TECAnalyzer(minimumSignal: minimumSignal)
        let inputs = files.map { ($0.id, $0.observations) }
        guard !inputs.isEmpty else { return }
        analysis = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            for (id, observations) in inputs {
                if Task.isCancelled { return }
                let result = await Task.detached(priority: .userInitiated) { analyzer.analyze(observations) }.value
                if Task.isCancelled { return }
                guard let self, let index = self.files.firstIndex(where: { $0.id == id }) else { continue }
                self.files[index].result = result
            }
        }
    }

    /// For tests: waits for the last change to be worked out.
    func finishAnalysis() async { await analysis?.value }

    // MARK: Export

    public func csv() -> String? {
        selectedFile.map { $0.result.csv(timeSystem: $0.observations.timeSystem) }
    }

    public var csvName: String {
        let base = selectedFile?.name.split(separator: ".").first.map(String.init) ?? "observations"
        return base + "-tec.csv"
    }
}
#endif
