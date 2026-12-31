// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The five-bit teleprinter code, often called Baudot. Letters are the
/// same everywhere (Recommendation ITU-T S.1, ITA2); a few figures differ
/// between the international and the American version.
public enum BaudotCode: String, Codable, Sendable, CaseIterable {
    /// American figures, used by radio amateurs.
    case american
    /// International Telegraph Alphabet No. 2, used by weather stations and others.
    case international

    /// The two shift codes, and those that print nothing.
    public static let toLetters = 31, toFigures = 27, blank = 0, lineFeed = 2, carriageReturn = 8, space = 4

    /// Characters by code, the first bit sent being the lowest. "\0" prints
    /// nothing: blank, the shifts, the bell and "who are you?".
    static let letters: [Character] = Array("\0E\nA SIU\rDRJNFCKTZLWHYPQOBG\0MXV\0".unicodeScalars.map { Character($0) })
    static let americanFigures: [Character] = Array("\03\n- \087\r$4',!:(5\")2#6019?&\0./;\0".unicodeScalars.map { Character($0) })
    static let internationalFigures: [Character] = Array("\03\n- '87\r\04\0,!:(5+)2£6019?&\0./=\0".unicodeScalars.map { Character($0) })

    func character(_ code: Int, figures: Bool) -> Character {
        guard figures else { return Self.letters[code] }
        return self == .american ? Self.americanFigures[code] : Self.internationalFigures[code]
    }

    /// Codes for a text, with the shifts it needs. Lower case is sent as
    /// upper case, "\n" as carriage return and line feed; characters the
    /// code lacks are left out.
    /// - Parameter shiftAfterSpace: send the figures shift again after each
    ///   space, for receivers that go back to letters there.
    public func codes(_ text: String, shiftAfterSpace: Bool = true) -> [Int] {
        let figures = self == .american ? Self.americanFigures : Self.internationalFigures
        var out = [Self.toLetters], inFigures = false
        for scalar in text.uppercased().unicodeScalars {
            let c = Character(scalar)
            if c == "\n" {
                out += [Self.carriageReturn, Self.lineFeed]
            } else if c == " " {
                out.append(Self.space)
                if shiftAfterSpace, inFigures { inFigures = false }
            } else if let code = Self.letters.firstIndex(of: c), c != "\0" {
                if inFigures { out.append(Self.toLetters) }
                inFigures = false
                out.append(code)
            } else if let code = figures.firstIndex(of: c), c != "\0" {
                if !inFigures { out.append(Self.toFigures) }
                inFigures = true
                out.append(code)
            }
        }
        return out
    }
}

/// How a radioteletype signal is sent.
public struct RTTYFormat: Sendable, Equatable {
    /// Bits a second.
    public var baud = 45.45
    /// Hertz between the two tones.
    public var shiftHz = 170.0
    /// Whether the mark tone is the lower one on the air. Amateurs send it higher.
    public var reversed = false
    /// Length of the stop element in bits.
    public var stopBits = 1.5

    public init(baud: Double = 45.45, shiftHz: Double = 170, reversed: Bool = false, stopBits: Double = 1.5) {
        self.baud = baud
        self.shiftHz = shiftHz
        self.reversed = reversed
        self.stopBits = stopBits
    }

    /// Amateur settings: about 45 baud and a narrow shift.
    public var isAmateur: Bool { baud < 48 && shiftHz < 250 }
    public var code: BaudotCode { isAmateur ? .american : .international }
}

/// Radioteletype waveforms, for test signals.
public enum RTTYModulator {
    /// Stretches of mark (true) and space (false), with their lengths in seconds.
    /// - Parameter idle: seconds of steady mark before each character, by its place.
    public static func elements(_ codes: [Int], format: RTTYFormat, idle: (Int) -> Double = { _ in 0 }) -> [(mark: Bool, length: Double)] {
        let bit = 1 / format.baud
        var out: [(mark: Bool, length: Double)] = []
        for (i, code) in codes.enumerated() {
            let wait = idle(i)
            if wait > 0 { out.append((true, wait)) }
            out.append((false, bit))
            for b in 0 ..< 5 { out.append((code >> b & 1 == 1, bit)) }
            out.append((true, format.stopBits * bit))
        }
        return out
    }

    /// Adds the signal to interleaved I/Q, the phase running on between
    /// tones. `gain` gives each tone's amplitude at a time.
    /// - Parameter markOffsetHz: the mark tone, from the center of the samples.
    public static func add(_ elements: [(mark: Bool, length: Double)], to iq: inout [Float], sampleRate: Double, markOffsetHz: Double,
                           format: RTTYFormat, startTime: Double, gain: (_ mark: Bool, _ time: Double) -> Double) {
        let spaceOffset = markOffsetHz + (format.reversed ? format.shiftHz : -format.shiftHz)
        var phase = 0.0, i = 0
        guard !elements.isEmpty else { return }
        var end = startTime + elements[0].length
        for k in max(0, Int((startTime * sampleRate).rounded(.up))) ..< iq.count / 2 {
            let t = Double(k) / sampleRate
            while t >= end {
                i += 1
                guard i < elements.count else { return }
                end += elements[i].length
            }
            let mark = elements[i].mark
            phase += 2 * Double.pi * (mark ? markOffsetHz : spaceOffset) / sampleRate
            let a = gain(mark, t)
            iq[2 * k] += Float(a * cos(phase))
            iq[2 * k + 1] += Float(a * sin(phase))
        }
    }
}
