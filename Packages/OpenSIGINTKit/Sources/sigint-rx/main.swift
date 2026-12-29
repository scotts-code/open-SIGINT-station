// open-SIGINT-station: sigint-rx, a command-line receiver check.
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Lists receivers and streams from one for a few seconds, printing what
// arrives each second: sample rate achieved, dropped samples, overloads and
// the strongest signal. It is the first hardware test for a new driver, before
// the app's waterfall is involved.
//
//   Tools/sigint-rx list
//   Tools/sigint-rx stream --frequency 10e6 --input hiz --seconds 10
//   Tools/sigint-rx stream --simulated --frequency 10e6
//   Tools/sigint-rx stream --hackrf --frequency 433.92e6 --rate 10e6

import Foundation
import SIGINTAnalysis
import SIGINTCore
import SIGINTHackRF
import SIGINTProfiles
import SIGINTSDRplay
import SIGINTSources

let usage = """
usage: sigint-rx list
       sigint-rx stream [options]

stream options:
  --simulated            use the simulated RSPduo instead of hardware
  --hackrf               use a HackRF One (receive only) instead of an SDRplay
  --device N             which listed receiver to use (default 0)
  --frequency HZ         center frequency (default 10e6)
  --rate SPS             sample rate (default 2e6)
  --input NAME           hiz, tuner1 or tuner2 (default hiz below 30 MHz, else tuner1)
  --dual HZ              dual-tuner mode, with tuner 2 at HZ (rate is 2e6)
  --gain-reduction DB    IF gain reduction, 20 to 59 (default 40)
  --lna N                LNA state (default 0)
  --agc                  turn AGC on (measurements need it off)
  --seconds S            how long to stream (default 5)

HackRF options (with --hackrf):
  --gain DB              IF plus baseband gain, 0 to 102 (default 32)
  --amp                  turn on the RF amp (+11 dB; keep the input below -5 dBm)
  --antenna-power        3.3 V on the antenna port for an active antenna
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sigint-rx: \(message)\n".utf8))
    exit(1)
}

struct Options {
    var simulated = false
    var device = 0
    var frequency = 10e6
    var rate = 2e6
    var input: String?
    var dual: Double?
    var gainReduction = 40.0
    var lna = 0.0
    var agc = false
    var seconds = 5.0
    var hackrf = false
    var gain = 32.0
    var amp = false
    var antennaPower = false
}

func parse(_ arguments: [String]) -> Options {
    var options = Options()
    var index = 0
    func value() -> String {
        index += 1
        guard index < arguments.count else { fail("\(arguments[index - 1]) needs a value\n\n\(usage)") }
        return arguments[index]
    }
    func number() -> Double {
        let text = value()
        guard let number = Double(text) else { fail("\(text) is not a number") }
        return number
    }
    while index < arguments.count {
        switch arguments[index] {
        case "--simulated": options.simulated = true
        case "--device": options.device = Int(number())
        case "--frequency": options.frequency = number()
        case "--rate": options.rate = number()
        case "--input": options.input = value()
        case "--dual": options.dual = number()
        case "--gain-reduction": options.gainReduction = number()
        case "--lna": options.lna = number()
        case "--agc": options.agc = true
        case "--seconds": options.seconds = number()
        case "--hackrf": options.hackrf = true
        case "--gain": options.gain = number()
        case "--amp": options.amp = true
        case "--antenna-power": options.antennaPower = true
        case let other: fail("unknown option \(other)\n\n\(usage)")
        }
        index += 1
    }
    return options
}

func settings(for options: Options) -> [ReceiverSettings] {
    if options.hackrf {
        var driverOptions: [String: Double] = [:]
        if options.amp { driverOptions[HackRFConfiguration.Option.amp] = 1 }
        if options.antennaPower { driverOptions[HackRFConfiguration.Option.antennaPower] = 1 }
        return [ReceiverSettings(sampleRate: options.rate, centerFrequencyHz: options.frequency, inputName: "ANTENNA",
                                 modeName: "receive", gain: .fixed(dB: options.gain), driverOptions: driverOptions)]
    }
    let gain: GainSetting = options.agc ? .agc : .fixed(dB: options.gainReduction)
    let driverOptions = [SDRplayConfiguration.Option.lnaState: options.lna]
    func inputName(_ key: String?, frequency: Double) -> String {
        switch key {
        case "hiz": return SDRplayConfiguration.tuner1HiZInput
        case "tuner1": return SDRplayConfiguration.tuner1Input
        case "tuner2": return SDRplayConfiguration.tuner2Input
        case nil: return frequency <= 30e6 ? SDRplayConfiguration.tuner1HiZInput : SDRplayConfiguration.tuner1Input
        case let other?: fail("unknown input \(other): use hiz, tuner1 or tuner2")
        }
    }
    if let second = options.dual {
        return [
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: options.frequency,
                             inputName: inputName(options.input, frequency: options.frequency), modeName: SDRplayConfiguration.dualTunerMode,
                             gain: gain, driverOptions: driverOptions),
            ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: second, inputName: SDRplayConfiguration.tuner2Input,
                             modeName: SDRplayConfiguration.dualTunerMode, gain: gain, driverOptions: driverOptions),
        ]
    }
    return [ReceiverSettings(sampleRate: options.rate, centerFrequencyHz: options.frequency,
                             inputName: inputName(options.input, frequency: options.frequency), modeName: "single tuner",
                             gain: gain, driverOptions: driverOptions)]
}

/// What arrived on one channel in the last second.
struct ChannelStats {
    var samples = 0
    var gaps = 0
    var droppedSamples = 0
    var nextIndex: Int?
    var peakDBFS: Float = -300
    var peakOffset = 0.0
    var analyzer = SpectrumAnalyzer(size: 4_096, window: .blackmanHarris)

    mutating func add(_ block: IQBlock) {
        if let nextIndex, block.startIndex != nextIndex {
            gaps += 1
            droppedSamples += max(0, block.startIndex - nextIndex)
        }
        nextIndex = block.startIndex + block.count
        samples += block.count
        guard let analyzer, let spectrum = analyzer.process(block.samples) else { return }
        for (bin, level) in spectrum.enumerated() where level > peakDBFS {
            peakDBFS = level
            peakOffset = analyzer.binOffset(bin, sampleRate: block.sampleRate)
        }
    }

    mutating func reset() {
        samples = 0
        gaps = 0
        droppedSamples = 0
        peakDBFS = -300
    }
}

func stream(_ options: Options) async {
    let driver: any ReceiverDriver
    if options.simulated {
        driver = SimulatedReceiverDriver()
    } else if options.hackrf {
        driver = HackRFDriver()
    } else {
        driver = SDRplayDriver()
    }
    let catalog = ReceiverCatalog(drivers: [driver])
    let entry = catalog.scan()[0]
    if let problem = entry.problem { fail(problem) }
    guard entry.devices.indices.contains(options.device) else { fail("no receiver \(options.device): run sigint-rx list") }
    let device = entry.devices[options.device]
    guard let driver = catalog.driver(named: device.driverName) else { fail("no driver for \(device.name)") }

    let channelSettings = settings(for: options)
    let receiver: any ReceiverSource
    do {
        receiver = try driver.open(device, settings: channelSettings, profile: nil)
    } catch {
        fail(error.localizedDescription)
    }
    for issue in channelSettings.flatMap({ receiver.profile.issues(with: $0) }) where !issue.isError {
        print("warning: \(issue.description)")
    }
    if let sdrplay = receiver as? SDRplayReceiver {
        sdrplay.onOverloadChange = { channel, overloaded in
            print("channel \(channel): \(overloaded ? "OVERLOAD: turn the gain down (raise the gain reduction or the LNA state)" : "overload cleared")")
        }
        if let version = SDRplayDriver.apiVersion { print("SDRplay API \(String(format: "%.2f", version))") }
    }
    if let hackrf = receiver as? HackRFReceiver {
        hackrf.onOverloadChange = { _, overloaded in
            print(overloaded ? "OVERLOAD: the ADC is clipping; lower --gain or turn off --amp" : "overload cleared")
        }
        if let version = HackRFDriver.libraryVersion { print("libhackrf \(version)") }
        print("note: \(hackrf.inputLimitWarning)")
    }
    print("streaming from \(device.name) for \(options.seconds) s")
    for (channel, settings) in channelSettings.enumerated() {
        print(String(format: "channel %d: %.6f MHz, %.3f MS/s, %@", channel, settings.centerFrequencyHz / 1e6,
                     settings.sampleRate / 1e6, settings.inputName ?? "default input"))
    }

    var stats = Array(repeating: ChannelStats(), count: channelSettings.count)
    let start = ContinuousClock.now
    var lastReport = start
    var totalDropped = 0
    for await block in receiver.makeBlockStream() {
        guard stats.indices.contains(block.channel) else { continue }
        stats[block.channel].add(block)
        let now = ContinuousClock.now
        if now - lastReport >= .seconds(1) {
            let elapsed = Double((now - lastReport).components.attoseconds) / 1e18 + Double((now - lastReport).components.seconds)
            for channel in stats.indices {
                let s = stats[channel]
                let frequency = (channelSettings[channel].centerFrequencyHz + s.peakOffset) / 1e6
                print(String(format: "ch%d  %.3f MS/s  gaps %d (%d samples)  peak %.1f dBFS at %.6f MHz",
                             channel, Double(s.samples) / elapsed / 1e6, s.gaps, s.droppedSamples, s.peakDBFS, frequency))
                totalDropped += s.droppedSamples
                stats[channel].reset()
            }
            lastReport = now
        }
        if now - start >= .seconds(options.seconds) { break }
    }
    if let hackrf = receiver as? HackRFReceiver {
        switch hackrf.clockInputDetected {
        case true?: print("CLKIN: external 10 MHz clock in use")
        case false?: print("CLKIN: no clock detected, running on the internal crystal")
        case nil: print("CLKIN: status unknown (firmware too old to report it)")
        }
    }
    if case .failed(let message) = receiver.state { print("receiver failed: \(message)") }
    receiver.close()
    print(totalDropped == 0 ? "done: no samples dropped" : "done: \(totalDropped) samples dropped")
}

func list() {
    let catalog = ReceiverCatalog(drivers: [SDRplayDriver(), HackRFDriver(), SimulatedReceiverDriver()])
    for entry in catalog.scan() {
        print("\(entry.driverName):")
        if let problem = entry.problem { print("  unavailable: \(problem)") }
        if entry.devices.isEmpty && entry.problem == nil { print("  no receivers attached") }
        for (index, device) in entry.devices.enumerated() {
            print("  \(index): \(device.name)")
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "list": list()
case "stream": await stream(parse(Array(arguments.dropFirst())))
case "--help", "-h", nil: print(usage)
case let other?: fail("unknown command \(other)\n\n\(usage)")
}
