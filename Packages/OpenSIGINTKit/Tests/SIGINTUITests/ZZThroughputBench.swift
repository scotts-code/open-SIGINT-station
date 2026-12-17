import XCTest
import Foundation
@testable import SIGINTUI
import SIGINTCore
import SIGINTAnalysis
import SIGINTAudio
import SIGINTDisplay
import SIGINTSources
import SIGINTProfiles
@testable import SIGINTMesh
@testable import SIGINTDecode

private func noise(_ n: Int, seed: UInt64 = 1) -> [Float] {
    var s = seed &* 6364136223846793005 &+ 1442695040888963407
    var out = [Float](repeating: 0, count: 2 * n)
    for i in 0 ..< 2 * n {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        out[i] = (Float(Int32(truncatingIfNeeded: s >> 32)) / Float(Int32.max)) * 0.05
    }
    return out
}
private func blocks(_ total: Int, block: Int = 65_536, rate: Double, center: Double) -> [IQBlock] {
    let base = noise(block * 8)
    var r: [IQBlock] = []
    var i = 0
    while i < total {
        let k = (i / block) % 8
        let s = Array(base[(2 * k * block) ..< (2 * (k + 1) * block)])
        r.append(IQBlock(samples: s, sampleRate: rate, centerFrequency: center, startIndex: i))
        i += block
    }
    return r
}
private func secs(_ body: () throws -> Void) rethrows -> Double {
    let t0 = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
}
private func report(_ name: String, _ seconds: Double, samples: Int) {
    let ns = seconds * 1e9 / Double(samples)
    print(String(format: "BENCH %-44@ %8.2f ns/sample  = %7.1f MS/s per core", name as NSString, ns, 1e3 / ns))
}

@MainActor
final class ZZThroughputBench: XCTestCase {
    func testSpectrum() async throws {
        let rate = 2e6
        let bl = blocks(20_000_000, rate: rate, center: 14e6)
        for size in [1024, 4096, 16384, 65536] {
            let a = SpectrumAnalyzer(size: size, window: .blackmanHarris)!
            a.averaging = 0.5
            let framing = SpectrumAnalyzer.framing(samplesPerLine: rate / 30, size: size)
            a.hop = framing.hop
            var lines = 0
            let t = secs {
                for b in bl {
                    a.accumulate(b.samples, limit: framing.frames)
                    while a.framesWaiting >= framing.frames, a.takeLine() != nil {
                        lines += 1
                        a.accumulate([], limit: framing.frames)
                    }
                }
            }
            report("spectrum FFT \(size) (accelerate=\(SpectrumAnalyzer.usesAccelerate))", t, samples: 20_000_000)
        }
    }

    func testCaptureBufferAndRecorder() async throws {
        let bl = blocks(20_000_000, rate: 2e6, center: 14e6)
        var buf = RollingIQBuffer(duration: 30, maximumBytesPerChannel: 4 << 30, storage: .int16)
        let t = secs { for b in bl { buf.append(b) } }
        report("rolling IQ buffer append (int16)", t, samples: 20_000_000)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("benchrec-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = RecordingContext(receiver: .rspduo, settings: ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 14e6))
        let rec = try IQRecorder(baseURL: dir.appendingPathComponent("r"), context: ctx)
        let t2 = try secs { for b in bl { _ = try rec.append(b) }; try rec.finish() }
        report("IQ recorder append+write", t2, samples: 20_000_000)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
        print("BENCH recorder bytes/sample \(Double(bytes) / 2e7)")
    }

    func testAudio() async throws {
        let bl = blocks(20_000_000, rate: 2e6, center: 14e6)
        for mode in [DemodMode.usb, .nfm, .am] {
            let d = AudioDemodulator(settings: DemodSettings(mode: mode, vfoFrequency: 14.2e6))
            let t = secs { for b in bl { _ = d.process(b) } }
            report("audio demod \(mode.rawValue) @2MS/s", t, samples: 20_000_000)
        }
        let z = VFOZoomAnalyzer()
        let t = secs { for b in bl { _ = z.process(b, vfo: 14.2e6, span: 12_000) } }
        report("listen zoom strip @2MS/s", t, samples: 20_000_000)
    }

    func testMainActorLine() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("benchsc-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = StationController(drivers: [SimulatedReceiverDriver()],
                                  profileDirectory: dir.appendingPathComponent("Profiles"),
                                  recordingsDirectory: dir.appendingPathComponent("Recordings"),
                                  historyRows: 1024, sessionURL: dir.appendingPathComponent("session.json"))
        for size in [4096, 16384, 65536] {
            c.waterfall.fftSize = size
            let base = noise(size)
            var rows: [[Float]] = []
            for k in 0 ..< 8 {
                var row = [Float](repeating: -100, count: size)
                for i in 0 ..< size {
                    var v: Float = abs(base[(2 * i + k) % (2 * size)])
                    v *= 300
                    v -= 100
                    if i % 997 == 0 { v += 40 }
                    row[i] = v
                }
                rows.append(row)
            }
            for i in 0 ..< 60 { c.receive(WaterfallRow(powerDB: rows[i % 8], centerFrequency: 14e6, sampleRate: 2e6, sampleIndex: i * 66_666)) }
            let n = 600
            let t = secs {
                for i in 60 ..< 60 + n { c.receive(WaterfallRow(powerDB: rows[i % 8], centerFrequency: 14e6, sampleRate: 2e6, sampleIndex: i * 66_666)) }
            }
            print(String(format: "BENCH main-actor line, %d bins: %.3f ms/line  -> %.1f%% of a core at 30 lines/s",
                         size, t * 1e3 / Double(n), t / Double(n) * 30 * 100))
        }
    }

    func testDecoders() async throws {
        let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())
        var hf = DecoderSettings(); hf.ft8Live = true; hf.wsprLive = true
        var mesh = DecoderSettings(); mesh.meshLive = true
        for (name, settings, center) in [("FT8+WSPR @14.1 MHz", hf, 14.1e6), ("Meshtastic LongFast @906.5 MHz", mesh, 906.5e6)] {
            let plan = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: 2e6, registry: registry)
            print("BENCH plan \(name): \(plan.jobs.count) jobs \(plan.jobs.map { $0.id })")
            let p = DecoderPipeline(plan: plan, registry: registry, centerHz: center, sampleRate: 2e6,
                                    timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 1_800_000_000, sampleRate: 2e6))
            let total = 2_000_000 * 64
            let bl = blocks(total, rate: 2e6, center: center)
            var events = 0
            let t = secs { for b in bl { events += p.ingest(b.samples, startIndex: b.startIndex)?.count ?? 0 } }
            report("decoders \(name) (64 s, incl. decode runs)", t, samples: total)
        }
    }

    /// Several streams at once, each on its own thread: buffer + FFT 4096, like one input's processing task.
    func testParallelStreams() async throws {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        print("BENCH cores \(cores) physmem \(ProcessInfo.processInfo.physicalMemory >> 30) GB")
        let per = 6_000_000
        let bl = blocks(per, rate: 2e6, center: 14e6)
        var counts = [1, 2, 4, cores, 2 * cores]
        counts = Array(Set(counts)).sorted()
        for k in counts {
            let group = DispatchGroup()
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0 ..< k {
                group.enter()
                Thread.detachNewThread {
                    var buf = RollingIQBuffer(duration: 30, maximumBytesPerChannel: 4 << 30, storage: .int16)
                    let a = SpectrumAnalyzer(size: 4096, window: .blackmanHarris)!
                    let framing = SpectrumAnalyzer.framing(samplesPerLine: 2e6 / 30, size: 4096)
                    a.hop = framing.hop
                    for b in bl {
                        buf.append(b)
                        a.accumulate(b.samples, limit: framing.frames)
                        while a.framesWaiting >= framing.frames, a.takeLine() != nil { a.accumulate([], limit: framing.frames) }
                    }
                    group.leave()
                }
            }
            group.wait()
            let t = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            print(String(format: "BENCH parallel %2d streams (buffer+FFT4096): aggregate %7.1f MS/s, %6.1f MS/s per stream", k,
                         Double(k * per) / t / 1e6, Double(per) / t / 1e6))
        }
    }
}
