// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CHackRFShim
import Foundation

/// A stand-in for libhackrf, installed into the shim's function table, so the
/// driver can be tested without a HackRF. `start_rx` runs a thread that
/// hands 8-bit I/Q transfers to the shim's callback, like libhackrf's
/// transfer thread; `close` waits for that thread, as hackrf_close does.
final class FakeLibHackRF: @unchecked Sendable {
    nonisolated(unsafe) static var shared = FakeLibHackRF()

    let lock = NSLock()
    private(set) var calls: [String] = []
    var serials = ["0000000000000000a06063c8234e925f"]
    var boardIDs: [Int32] = [0x6089]
    /// What hackrf_get_clkin_status reports; nil makes it fail.
    var clkinStatus: UInt8? = 1
    /// Every I and Q value in the transfers.
    var sampleValue: Int8 = 20
    var bytesPerTransfer = 8_192

    private var callback: oss_hackrf_rx_callback?
    private var context: UnsafeMutableRawPointer?
    private var running = false
    private var finished: DispatchSemaphore?
    private var listStorage: [UnsafeMutablePointer<CChar>?] = []
    private var boardStorage: [Int32] = []
    private var list = oss_hackrf_device_list()

    nonisolated(unsafe) static let device = UnsafeMutableRawPointer(bitPattern: 0x1)!

    func record(_ call: String) {
        lock.withLock { calls.append(call) }
    }

    func callNames() -> [String] { lock.withLock { calls } }

    func clearCalls() { lock.withLock { calls.removeAll() } }

    static func install() {
        shared = FakeLibHackRF()
        var api = oss_hackrf_api()
        api.initialize = { 0 }
        api.device_list = { FakeLibHackRF.shared.makeList() }
        api.device_list_free = { _ in FakeLibHackRF.shared.record("device_list_free") }
        api.open_by_serial = { serial, device in
            FakeLibHackRF.shared.record("open \(serial.map { String(cString: $0) } ?? "first")")
            device?.pointee = FakeLibHackRF.device
            return 0
        }
        api.close = { _ in FakeLibHackRF.shared.close() }
        api.start_rx = { _, callback, context in FakeLibHackRF.shared.start(callback: callback, context: context) }
        api.stop_rx = { _ in FakeLibHackRF.shared.stop() }
        api.set_freq = { _, hz in FakeLibHackRF.shared.record("freq \(hz)"); return 0 }
        api.set_sample_rate = { _, hz in FakeLibHackRF.shared.record("rate \(Int(hz))"); return 0 }
        api.set_baseband_filter_bandwidth = { _, hz in FakeLibHackRF.shared.record("filter \(hz)"); return 0 }
        api.set_amp_enable = { _, on in FakeLibHackRF.shared.record("amp \(on)"); return 0 }
        api.set_lna_gain = { _, dB in FakeLibHackRF.shared.record("lna \(dB)"); return 0 }
        api.set_vga_gain = { _, dB in FakeLibHackRF.shared.record("vga \(dB)"); return 0 }
        api.set_antenna_enable = { _, on in FakeLibHackRF.shared.record("antenna \(on)"); return 0 }
        api.error_name = { _ in UnsafePointer(FakeLibHackRF.errorName) }
        api.get_clkin_status = { _, status in
            guard let value = FakeLibHackRF.shared.lock.withLock({ FakeLibHackRF.shared.clkinStatus }) else { return -1000 }
            status?.pointee = value
            return 0
        }
        api.library_version = { UnsafePointer(FakeLibHackRF.version) }
        oss_hackrf_install_api(&api)
    }

    static func uninstall() {
        oss_hackrf_install_api(nil)
    }

    nonisolated(unsafe) static let errorName = strdup("HACKRF_ERROR_LIBUSB")!
    nonisolated(unsafe) static let version = strdup("fake-2026.01")!

    private func makeList() -> UnsafeMutablePointer<oss_hackrf_device_list>? {
        lock.withLock {
            listStorage.forEach { free($0) }
            listStorage = serials.map { strdup($0) }
            boardStorage = boardIDs
            list = oss_hackrf_device_list()
            list.devicecount = Int32(serials.count)
            return withUnsafeMutablePointer(to: &list) { pointer in
                listStorage.withUnsafeMutableBufferPointer { pointer.pointee.serial_numbers = $0.baseAddress }
                boardStorage.withUnsafeMutableBufferPointer { pointer.pointee.usb_board_ids = $0.baseAddress }
                return pointer
            }
        }
    }

    private func start(callback: oss_hackrf_rx_callback?, context: UnsafeMutableRawPointer?) -> Int32 {
        record("start_rx")
        let done = DispatchSemaphore(value: 0)
        lock.withLock {
            self.callback = callback
            self.context = context
            running = true
            finished = done
        }
        let thread = Thread { [self] in
            var buffer = [UInt8](repeating: 0, count: 0)
            while true {
                let (go, callback, context, value, size) = lock.withLock {
                    (running, self.callback, self.context, sampleValue, bytesPerTransfer)
                }
                guard go, let callback else { break }
                if buffer.count != size { buffer = [UInt8](repeating: 0, count: size) }
                for i in 0 ..< size { buffer[i] = UInt8(bitPattern: i % 2 == 0 ? value : -value) }
                let result = buffer.withUnsafeMutableBufferPointer { bytes -> Int32 in
                    var transfer = oss_hackrf_transfer(device: FakeLibHackRF.device, buffer: bytes.baseAddress,
                                                       buffer_length: Int32(size), valid_length: Int32(size),
                                                       rx_ctx: context, tx_ctx: nil)
                    return callback(&transfer)
                }
                if result != 0 { break }
                Thread.sleep(forTimeInterval: 0.002)
            }
            done.signal()
        }
        thread.start()
        return 0
    }

    private func stop() -> Int32 {
        record("stop_rx")
        lock.withLock { running = false }
        return 0
    }

    private func close() -> Int32 {
        record("close")
        let done = lock.withLock { () -> DispatchSemaphore? in
            running = false
            defer { finished = nil }
            return finished
        }
        done?.wait()
        return 0
    }
}
