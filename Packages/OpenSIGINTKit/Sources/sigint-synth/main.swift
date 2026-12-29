// open-SIGINT-station: sigint-synth, the synthetic recording generator.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Run from the repository root with Tools/sigint-synth, or
//   swift run --package-path Packages/OpenSIGINTKit sigint-synth --help

import Foundation
import SIGINTSynthesis

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sigint-synth: \(message)\n".utf8))
    exit(1)
}

func run() throws {
    let command: SynthCommand
    do {
        command = try SynthCommand.parse(Array(CommandLine.arguments.dropFirst()))
    } catch let error as SynthCommand.ParseError {
        fail("\(error.description)\n\n\(SynthCommand.usage)")
    }

    switch command {
    case .help:
        print(SynthCommand.usage)
    case .listPresets:
        for name in ScenePresets.names {
            print("\(name): \(ScenePresets.scene(named: name)?.description ?? "")")
        }
    case .printScene(let source, let overrides):
        let scene = try SynthCommand.loadScene(source, overrides: overrides)
        print(String(decoding: try scene.encoded(), as: UTF8.self))
    case .write(let source, let overrides, let outputBase, let truthPath, let perPulse):
        let scene = try SynthCommand.loadScene(source, overrides: overrides)
        let base = URL(fileURLWithPath: outputBase)
        try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let truthPath, FileManager.default.fileExists(atPath: truthPath) {
            fail("\(truthPath) already exists")
        }
        let truth = try SynthRenderer.write(scene, to: base, options: SynthWriteOptions(perPulseAnnotations: perPulse))
        if let truthPath {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(truth).write(to: URL(fileURLWithPath: truthPath), options: .withoutOverwriting)
        }
        let pulses = truth.emitters.reduce(0) { $0 + $1.pulses.count }
        let bursts = truth.emitters.reduce(0) { $0 + $1.bursts.count }
        print("wrote \(base.lastPathComponent).sigmf-data (\(truth.sampleCount) samples) and .sigmf-meta: \(truth.emitters.count) emitters, \(pulses) pulses, \(bursts) bursts")
    }
}

do {
    try run()
} catch {
    fail(error.localizedDescription)
}
