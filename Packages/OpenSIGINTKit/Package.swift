// swift-tools-version: 5.10
// open-SIGINT-station: shared code for the Mac, iPad and iPhone apps.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import PackageDescription

// Full data-race checking for the newer modules (Swift 6 behavior under the
// 5.10 tools version).
let strictConcurrency: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

/// Where the FreeDV sources look for their headers, Opus's first.
let freedvHeaders = [".", "ThirdParty/opus/include", "ThirdParty/opus/celt", "ThirdParty/opus/dnn", "ThirdParty/opus", "ThirdParty/rade_c",
                     "ThirdParty/freedv-backend/pipeline"]

let package = Package(
    name: "OpenSIGINTKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        // One product so the app links a single dependency; each target is
        // still its own module with its own job.
        .library(
            name: "OpenSIGINTKit",
            targets: [
                "SIGINTCore", "SIGINTProfiles", "SIGINTSources", "SIGINTAnalysis", "SIGINTUI",
                "SIGINTLoRa", "SIGINTMesh", "SIGINTFlipper", "SIGINTMeasure", "SIGINTDetect",
                "SIGINTIdentify", "SIGINTDecode", "SIGINTSDRplay", "SIGINTHackRF", "SIGINTDisplay", "SIGINTAudio",
                "SIGINTPropagation", "SIGINTScan", "SIGINTFrames", "SIGINTRadar", "SIGINTStation",
                "SIGINTOrbit",
                "SIGINTIonosphere", "SIGINTFreeDV", "SIGINTMemories", "SIGINTOperations",
            ]
        ),
        // Synthetic test signals, for tests and the sigint-synth tool.
        .library(name: "SIGINTSynthesis", targets: ["SIGINTSynthesis"]),
        .executable(name: "sigint-synth", targets: ["sigint-synth"]),
        // Receiver check from the command line: Tools/sigint-rx.
        .executable(name: "sigint-rx", targets: ["sigint-rx"]),
        // Satellite passes and Doppler from the command line: Tools/sigint-orbit.
        .executable(name: "sigint-orbit", targets: ["sigint-orbit"]),
    ],
    targets: [
        // C++ DSP core behind a C interface. FFTs use Accelerate vDSP on Apple
        // platforms and a portable radix-2 FFT elsewhere.
        .target(
            name: "CDSPCore",
            // Optimized in debug builds too: unoptimized, the signal
            // processing runs about 18 times slower, and the app is mostly
            // run from Xcode, which makes debug builds.
            cxxSettings: [.unsafeFlags(["-O2"], .when(configuration: .debug))],
            linkerSettings: [
                .linkedFramework("Accelerate", .when(platforms: [.macOS, .iOS])),
            ]
        ),
        // Shared types: IQ blocks, the signal source protocol, SigMF.
        .target(name: "SIGINTCore"),
        // Signal sources: recorded files, the receiver interface every driver
        // implements, and a simulated receiver for running without hardware.
        .target(name: "SIGINTSources", dependencies: ["SIGINTCore", "SIGINTProfiles", "CDSPCore"]),
        // SDRplay receivers (the RSPduo). The C shim is compiled against the
        // SDRplay API headers when they are installed in /usr/local/include
        // and loads the API library at run time; without them it builds as a
        // stub that reports the API missing. Neither the headers nor the
        // library are in this repository. Driver
        // isolation: only these two targets touch the API (CONTRIBUTING.md).
        .target(
            name: "CSDRplayShim",
            cSettings: [
                .unsafeFlags(["-I/usr/local/include"], .when(platforms: [.macOS, .linux])),
            ],
            linkerSettings: [
                .linkedLibrary("dl", .when(platforms: [.linux])),
            ]
        ),
        .target(name: "SIGINTSDRplay", dependencies: ["CSDRplayShim", "SIGINTSources", "SIGINTProfiles", "SIGINTCore"],
                swiftSettings: strictConcurrency),
        // HackRF One, receive only. The C shim loads libhackrf (BSD-3-Clause)
        // at run time and declares the few receive calls it uses itself, so
        // no libhackrf header or library is needed to build or test. Its
        // function table has no transmit entry.
        .target(
            name: "CHackRFShim",
            linkerSettings: [
                .linkedLibrary("dl", .when(platforms: [.linux])),
            ]
        ),
        .target(name: "SIGINTHackRF", dependencies: ["CHackRFShim", "SIGINTSources", "SIGINTProfiles", "SIGINTCore"],
                swiftSettings: strictConcurrency),
        // Signal processing in Swift, built on the C++ core.
        .target(name: "SIGINTAnalysis", dependencies: ["SIGINTCore", "CDSPCore"]),
        // What the waterfall and spectrum show, independent of how they are
        // drawn: color maps, dB scale, zoom and pan, row history.
        .target(name: "SIGINTDisplay", swiftSettings: strictConcurrency),
        // Listening: the AM/SSB/CW/FM demodulator (C++ core), WAV files and
        // the speaker output.
        .target(name: "SIGINTAudio", dependencies: ["SIGINTCore", "CDSPCore"], swiftSettings: strictConcurrency),
        // Automatic scanning across more spectrum than one capture: scan
        // plans, settling and adaptive dwell, revisits, the stitched survey
        // and per-band noise against ITU-R P.372. Pure Swift and time-driven,
        // so it is tested without a receiver.
        .target(name: "SIGINTScan", dependencies: ["SIGINTDisplay", "SIGINTProfiles"], swiftSettings: strictConcurrency),
        // Radar analysis on top of the Phase 2 measurements: pulsed and swept
        // emitters with their pulses, derived radar parameters (range,
        // beamwidth, rotation), plot data and exports. It measures nothing
        // itself; it gathers what SIGINTMeasure and SIGINTDetect measure.
        .target(name: "SIGINTRadar", dependencies: ["SIGINTCore", "SIGINTDetect", "SIGINTMeasure"], swiftSettings: strictConcurrency),
        // Memories: saved frequencies with their settings, in banks, station
        // lists, and the files they come from (CHIRP's CSV, RT Systems' radio
        // files). Foundation only.
        .target(name: "SIGINTMemories", swiftSettings: strictConcurrency),
        // The station engine (core engine refactor): sample rings per tuner
        // first, then source engines, channels, the signal log and command
        // handling. No SwiftUI or AppKit, so it builds and is tested on
        // Linux, and a headless station can run it with no window.
        .target(name: "SIGINTStation", dependencies: ["SIGINTCore", "SIGINTProfiles", "SIGINTSources", "SIGINTAnalysis", "SIGINTDisplay", "SIGINTAudio",
                                                "CDSPCore"],
                swiftSettings: strictConcurrency),
        // What the station does by itself (schedules, alert rules, summaries,
        // scans, finding and saving events and carriers), without a window.
        .target(name: "SIGINTOperations", dependencies: ["SIGINTAudio", "SIGINTCore", "SIGINTDecode", "SIGINTDetect", "SIGINTDisplay", "SIGINTMeasure", "SIGINTMesh",
                                                   "SIGINTScan", "SIGINTSources", "SIGINTStation"], swiftSettings: strictConcurrency),
        // SwiftUI views shared by every platform.
        .target(name: "SIGINTUI", dependencies: ["SIGINTCore", "SIGINTStation", "SIGINTSources", "SIGINTAnalysis", "SIGINTDisplay",
                                           "SIGINTProfiles", "SIGINTMeasure", "SIGINTDetect", "SIGINTSDRplay", "SIGINTHackRF", "SIGINTAudio",
                                           "SIGINTPropagation", "SIGINTScan", "SIGINTFlipper", "SIGINTFrames", "SIGINTIdentify",
                                           "SIGINTDecode", "SIGINTRadar", "SIGINTMesh", "SIGINTIonosphere", "SIGINTFreeDV", "SIGINTMemories", "SIGINTOperations"],
                resources: [.process("Resources")]),

        // Deterministic synthetic scenes with exact ground truth, for testing
        // detection and measurement. Not linked into the app.
        .target(name: "SIGINTSynthesis", dependencies: ["SIGINTCore", "SIGINTLoRa"], swiftSettings: strictConcurrency),
        // Receiver capability and antenna profiles, their storage, and the
        // accuracy model that turns them into measurement uncertainties.
        .target(name: "SIGINTProfiles", dependencies: ["SIGINTCore"],
                resources: [.process("Resources")], swiftSettings: strictConcurrency),
        // LoRa physical layer: chirp detection, spreading factor and bandwidth
        // measurement, synchronization and frame decoding.
        .target(name: "SIGINTLoRa", dependencies: ["SIGINTCore", "CDSPCore", "SIGINTProfiles"], swiftSettings: strictConcurrency),
        // Meshtastic on top of LoRa: presets, packet headers, protobufs,
        // decryption for channels the user is a member of, and the node list.
        .target(name: "SIGINTMesh", dependencies: ["SIGINTLoRa", "SIGINTCore", "SIGINTDecode"], swiftSettings: strictConcurrency),
        // Flipper Zero imports: ESP32 Marauder passive Wi-Fi scans (pcap and
        // serial logs).
        .target(name: "SIGINTFlipper", dependencies: ["SIGINTCore"], swiftSettings: strictConcurrency),
        // Phase 2 measurement models and list-level analysis: values with
        // uncertainty, PDWs, PRI, scan, bandwidth, grouping and reports.
        // Pure Swift, so it can be tested and reused without the DSP core.
        .target(name: "SIGINTMeasure", dependencies: ["SIGINTCore"], swiftSettings: strictConcurrency),
        // Phase 2 sample-level detection through the C++ core (band selection,
        // spectrogram CFAR, pulse extraction), the measurement pipeline, and
        // the adapter that feeds it receiver-profile uncertainties.
        .target(name: "SIGINTDetect", dependencies: ["SIGINTMeasure", "SIGINTProfiles", "SIGINTCore", "CDSPCore"],
                swiftSettings: strictConcurrency),
        // Phase 4 identification on top of the measurements: signature
        // library format and matcher, frequency allocation lookup and the
        // unidentified log. Pure Swift; reads only SignalReport.
        .target(name: "SIGINTIdentify", dependencies: ["SIGINTMeasure"],
                resources: [.process("Resources")], swiftSettings: strictConcurrency),
        // Decoder plug-ins behind the privacy gate (N-12): the decoder
        // protocol, the registry that checks the blocklist before any
        // decoder runs, and the decoders themselves.
        .target(name: "SIGINTDecode", dependencies: ["SIGINTCore", "CDSPCore"],
                exclude: ["FT8/ThirdParty"], swiftSettings: strictConcurrency),
        // The receive side of the FreeDV project's RADE library, with the parts
        // of Opus it needs (ThirdParty/README.md), behind a small C
        // interface. Optimized in debug builds too, like CDSPCore: it runs
        // neural networks in real time.
        .target(
            name: "CFreeDV",
            exclude: ["ThirdParty/README.md", "ThirdParty/rade_c/LICENSE", "ThirdParty/opus/COPYING", "ThirdParty/freedv-backend/LICENSE"],
            cSettings: freedvHeaders.map { .headerSearchPath($0) } + [
                .define("HAVE_CONFIG_H"), .unsafeFlags(["-O2"], .when(configuration: .debug)),
            ],
            cxxSettings: freedvHeaders.map { .headerSearchPath($0) } + [.unsafeFlags(["-O2"], .when(configuration: .debug))]
        ),
        // FreeDV digital voice: both versions of RADE, automatic centering and
        // call signs. The trained models are files in its resources.
        .target(name: "SIGINTFreeDV", dependencies: ["CFreeDV", "CDSPCore", "SIGINTCore", "SIGINTDecode"],
                resources: [.process("Resources")], swiftSettings: strictConcurrency),
        // The bits workspace: signal traces, burst finding, slicing OOK, ASK,
        // 2-FSK and BPSK into chips, line decoding, frame structure, CRC
        // search, and CSV and pcap export behind the bits-saving switch.
        // Slicing runs only through the decoder registry (privacy gate).
        .target(name: "SIGINTFrames", dependencies: ["SIGINTCore", "SIGINTMeasure", "SIGINTDecode"], swiftSettings: strictConcurrency),
        // Propagation context: space weather from NOAA SWPC and ionosonde
        // values, fetched only when turned on, cached on disk, and explained
        // in plain language for the timeline. Foundation only.
        .target(name: "SIGINTPropagation", swiftSettings: strictConcurrency),
        // Satellite orbits: OMM and TLE elements, SGP4/SDP4 (a port of the
        // Vallado et al. reference code), station geometry, pass prediction
        // and the Doppler shift at the station. Foundation only, so it builds
        // and is tested on Linux.
        .target(name: "SIGINTOrbit", swiftSettings: strictConcurrency),
        // Command-line passes and Doppler tables: Tools/sigint-orbit.
        .executableTarget(name: "sigint-orbit", dependencies: ["SIGINTOrbit"], swiftSettings: strictConcurrency),
        // Ionosphere measurements from navigation satellites: reading GNSS
        // observation files (RINEX), electron content (TEC) and how unevenly
        // it changes (ROTI). Foundation only, no receiver needed.
        .target(name: "SIGINTIonosphere", swiftSettings: strictConcurrency),
        // Command-line front end: Tools/sigint-synth.
        .executableTarget(name: "sigint-synth", dependencies: ["SIGINTSynthesis"], swiftSettings: strictConcurrency),
        // Command-line receiver check: Tools/sigint-rx.
        .executableTarget(name: "sigint-rx", dependencies: ["SIGINTSDRplay", "SIGINTHackRF", "SIGINTSources", "SIGINTAnalysis", "SIGINTProfiles", "SIGINTCore"]),

        .testTarget(name: "SIGINTCoreTests", dependencies: ["SIGINTCore"]),
        .testTarget(name: "SIGINTStationTests", dependencies: ["SIGINTStation", "SIGINTCore", "SIGINTSources", "SIGINTAnalysis", "SIGINTDisplay", "SIGINTProfiles",
                                                             "SIGINTAudio", "CDSPCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTSourcesTests", dependencies: ["SIGINTSources", "SIGINTCore", "SIGINTAnalysis", "SIGINTProfiles"]),
        // Swift 6.1's Linux Observation library refers to a runtime symbol
        // it does not export; allowing that at link time lets the
        // controller tests run on Linux too.
        .testTarget(name: "SIGINTUITests", dependencies: ["SIGINTUI", "SIGINTIdentify", "SIGINTStation", "SIGINTSources", "SIGINTProfiles", "SIGINTMeasure", "SIGINTCore", "SIGINTDisplay",
                                                   "SIGINTPropagation", "SIGINTFrames", "SIGINTDecode", "SIGINTMesh", "SIGINTSynthesis", "SIGINTDetect", "SIGINTIonosphere", "SIGINTFreeDV", "SIGINTMemories", "SIGINTOperations"],
                    linkerSettings: [.unsafeFlags(["-Xlinker", "--allow-shlib-undefined"], .when(platforms: [.linux]))]),
        .testTarget(name: "SIGINTOperationsTests", dependencies: ["SIGINTOperations", "SIGINTCore", "SIGINTDecode", "SIGINTDetect", "SIGINTDisplay", "SIGINTProfiles", "SIGINTScan",
                                                                  "SIGINTSources", "SIGINTStation"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTMemoriesTests", dependencies: ["SIGINTMemories"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTAudioTests", dependencies: ["SIGINTAudio", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTScanTests", dependencies: ["SIGINTScan", "SIGINTDisplay", "SIGINTProfiles"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTDisplayTests", dependencies: ["SIGINTDisplay"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTHackRFTests", dependencies: ["SIGINTHackRF", "CHackRFShim", "SIGINTSources", "SIGINTProfiles", "SIGINTCore"],
                    swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTSDRplayTests", dependencies: ["SIGINTSDRplay", "CSDRplayShim", "SIGINTSources", "SIGINTProfiles"],
                    swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTAnalysisTests", dependencies: ["SIGINTAnalysis", "CDSPCore", "SIGINTCore"]),
        .testTarget(name: "SIGINTProfilesTests", dependencies: ["SIGINTProfiles", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTSynthesisTests", dependencies: ["SIGINTSynthesis", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTLoRaTests", dependencies: ["SIGINTLoRa", "SIGINTSynthesis", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTMeshTests", dependencies: ["SIGINTMesh", "SIGINTLoRa", "SIGINTSynthesis", "SIGINTDecode", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTFlipperTests", dependencies: ["SIGINTFlipper", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTMeasureTests", dependencies: ["SIGINTMeasure"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTIdentifyTests",
                    dependencies: ["SIGINTIdentify", "SIGINTDetect", "SIGINTMeasure", "SIGINTProfiles", "SIGINTSynthesis"],
                    swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTRadarTests",
                    dependencies: ["SIGINTRadar", "SIGINTDetect", "SIGINTMeasure", "SIGINTProfiles", "SIGINTSynthesis", "SIGINTCore"],
                    swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTPropagationTests", dependencies: ["SIGINTPropagation"], swiftSettings: strictConcurrency),
        // The SGP4 verification set (SGP4-VER.TLE, tcppver.out) from Vallado
        // et al., AIAA 2006-6753, in Resources.
        .testTarget(name: "SIGINTOrbitTests", dependencies: ["SIGINTOrbit"],
                    resources: [.copy("Resources")], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTIonosphereTests", dependencies: ["SIGINTIonosphere"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTFramesTests",
                    dependencies: ["SIGINTFrames", "SIGINTDecode", "SIGINTDetect", "SIGINTSynthesis", "SIGINTCore", "SIGINTMeasure"],
                    swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTFreeDVTests", dependencies: ["SIGINTFreeDV", "CFreeDV", "SIGINTCore", "SIGINTDecode"],
                    resources: [.copy("Resources")], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTDecodeTests", dependencies: ["SIGINTDecode", "SIGINTCore"], swiftSettings: strictConcurrency),
        .testTarget(name: "SIGINTDetectTests",
                    dependencies: ["SIGINTDetect", "SIGINTMeasure", "SIGINTProfiles", "SIGINTSynthesis", "SIGINTCore", "CDSPCore"],
                    swiftSettings: strictConcurrency),
    ],
    cxxLanguageStandard: .cxx20
)
