// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One way a receiver delivers I/Q samples to the host, as a profile
/// records it. This describes the transport so a driver can be planned; it
/// does not change any accuracy figure (those come from the profile's
/// operating modes, reference and ADC fields).
public struct IQInterface: Codable, Sendable, Equatable {
    /// The kind of transport.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A vendor USB interface that streams digital I/Q in bulk
        /// transfers, such as Icom's USB I/Q port.
        case usbBulk
        /// Analog I/Q on a stereo jack, digitized by a sound card.
        case soundCardAnalog
        /// An analog IF output that needs an external digitizer (a sound
        /// card I/Q board or an SDR) before there is any I/Q at all.
        case ifOutput
        /// Digital I/Q over Ethernet, such as VITA-49 packets.
        case network
    }

    /// Whether this project has a driver for the interface.
    public enum DriverStatus: String, Codable, Sendable, CaseIterable {
        /// A driver exists in this project.
        case available
        /// Planned; listed in Docs/future-features.md.
        case planned
        /// The manufacturer has announced the interface but not documented
        /// it publicly yet, so no driver can be written.
        case awaitingDocumentation
    }

    public var kind: Kind
    /// The connector or stream name as the manufacturer labels it.
    public var name: String
    /// Sample format on the wire, if known, such as "int16 little-endian, I then Q".
    public var sampleFormat: String?
    /// How the host controls the radio while streaming, such as "CI-V over the same USB link".
    public var control: String?
    public var driverStatus: DriverStatus
    /// What a driver would need, in a sentence or two.
    public var driverNotes: String?

    public init(kind: Kind, name: String, sampleFormat: String? = nil, control: String? = nil,
                driverStatus: DriverStatus = .planned, driverNotes: String? = nil) {
        self.kind = kind
        self.name = name
        self.sampleFormat = sampleFormat
        self.control = control
        self.driverStatus = driverStatus
        self.driverNotes = driverNotes
    }
}

/// A document a profile's figures come from.
public struct ProfileSource: Codable, Sendable, Equatable {
    public var title: String
    public var url: String?
    /// Which figures this source supports.
    public var supports: String?

    public init(title: String, url: String? = nil, supports: String? = nil) {
        self.title = title
        self.url = url
        self.supports = supports
    }
}
