// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Argument parsing for the `sigint-synth` tool, kept in the library so it
/// can be unit tested. The executable only runs the parsed command.
public enum SynthCommand: Equatable, Sendable {
    case help
    case listPresets
    /// Print a scene as JSON (a template to edit).
    case printScene(source: SceneSource, overrides: SceneOverrides)
    /// Render a scene to a SigMF recording.
    case write(source: SceneSource, overrides: SceneOverrides, outputBase: String, truthJSONPath: String?, perPulseAnnotations: Bool)

    public enum SceneSource: Equatable, Sendable {
        case preset(String)
        case file(String)
    }

    public struct SceneOverrides: Equatable, Sendable {
        public var seed: UInt64?
        public var duration: Double?
        public var noisePowerDBFS: Double?

        public init(seed: UInt64? = nil, duration: Double? = nil, noisePowerDBFS: Double? = nil) {
            self.seed = seed
            self.duration = duration
            self.noisePowerDBFS = noisePowerDBFS
        }

        public func apply(to scene: SynthScene) -> SynthScene {
            var scene = scene
            if let seed { scene.seed = seed }
            if let duration { scene.duration = duration }
            if let noisePowerDBFS { scene.noisePowerDBFS = noisePowerDBFS }
            return scene
        }
    }

    public static let usage = """
    sigint-synth: write synthetic SigMF recordings with exact ground truth.

    USAGE
      sigint-synth (--preset NAME | --scene FILE.json) --out BASE [options]
      sigint-synth (--preset NAME | --scene FILE.json) --print-scene [options]
      sigint-synth --list-presets

    OPTIONS
      --preset NAME            a built-in scene (see --list-presets)
      --scene FILE             a scene JSON file (start from --print-scene)
      --out BASE               output path without extension; writes
                               BASE.sigmf-meta and BASE.sigmf-data
      --truth-json FILE        also write the full ground truth as JSON
      --no-pulse-annotations   one annotation per emitter only
      --seed N                 override the scene's random seed
      --duration SECONDS       override the scene's length
      --noise-dbfs DB          override the total noise power
      --print-scene            print the scene JSON and exit
      -h, --help               show this help

    Existing files are never overwritten. Recordings are synthetic (no real
    signals or locations), so the privacy check allows committing them as
    Samples/synthetic_*.
    """

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public var description: String
    }

    public static func parse(_ arguments: [String]) throws -> SynthCommand {
        var source: SceneSource?
        var overrides = SceneOverrides()
        var output: String?
        var truthPath: String?
        var perPulse = true
        var printScene = false
        var index = 0

        func value(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw ParseError(description: "\(flag) needs a value") }
            return arguments[index]
        }
        func number(for flag: String) throws -> Double {
            let text = try value(for: flag)
            guard let number = Double(text), number.isFinite else { throw ParseError(description: "\(flag) needs a number, not \(text)") }
            return number
        }
        func setSource(_ new: SceneSource) throws {
            guard source == nil else { throw ParseError(description: "give either --preset or --scene, once") }
            source = new
        }

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "-h", "--help": return .help
            case "--list-presets": return .listPresets
            case "--preset": try setSource(.preset(try value(for: argument)))
            case "--scene": try setSource(.file(try value(for: argument)))
            case "--out": output = try value(for: argument)
            case "--truth-json": truthPath = try value(for: argument)
            case "--no-pulse-annotations": perPulse = false
            case "--print-scene": printScene = true
            case "--seed":
                let text = try value(for: argument)
                guard let seed = UInt64(text) else { throw ParseError(description: "--seed needs a whole number from 0, not \(text)") }
                overrides.seed = seed
            case "--duration":
                let duration = try number(for: argument)
                guard duration > 0 else { throw ParseError(description: "--duration must be positive") }
                overrides.duration = duration
            case "--noise-dbfs": overrides.noisePowerDBFS = try number(for: argument)
            default: throw ParseError(description: "unknown option \(argument)")
            }
            index += 1
        }

        guard let source else { throw ParseError(description: "give a scene with --preset NAME or --scene FILE") }
        if case .preset(let name) = source, !ScenePresets.names.contains(name) {
            throw ParseError(description: "unknown preset \(name); presets: \(ScenePresets.names.joined(separator: ", "))")
        }
        if printScene { return .printScene(source: source, overrides: overrides) }
        guard let output else { throw ParseError(description: "give an output path with --out BASE") }
        return .write(source: source, overrides: overrides, outputBase: output, truthJSONPath: truthPath, perPulseAnnotations: perPulse)
    }

    /// Loads the scene a command names and applies its overrides.
    public static func loadScene(_ source: SceneSource, overrides: SceneOverrides) throws -> SynthScene {
        let scene: SynthScene
        switch source {
        case .preset(let name):
            guard let preset = ScenePresets.scene(named: name) else { throw ParseError(description: "unknown preset \(name)") }
            scene = preset
        case .file(let path):
            scene = try SynthScene.decode(from: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        return overrides.apply(to: scene)
    }
}
