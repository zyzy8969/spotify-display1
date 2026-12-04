import CoreBluetooth
import Foundation

/// The L2CAP channel image transfers use when the board says `CAPS:l2cap:<psm>` (BLE_PROTOCOL 1.30,
/// `docs/L2CAP_PLAN.md`). Owns the channel's streams; `BLEManager` decides what to write and when.
///
/// Data on the channel does not wake a suspended app (spike, 2026-12-04): a backgrounded transfer is refilled
/// on the board's GATT notifies (`RX:`, heartbeat), and while the app is awake on `onWake`
/// (`hasSpaceAvailable`). Used on the main thread only (streams are scheduled on the main run loop).
final class L2CAPLink: NSObject, StreamDelegate {
    private(set) var channel: CBL2CAPChannel?
    private var failed = false
    /// The output stream has room again.
    private var onWake: (() -> Void)?
    /// The channel failed or ended; the argument says why.
    private var onClosed: ((String) -> Void)?

    var isOpen: Bool { channel != nil && !failed }

    func attach(_ ch: CBL2CAPChannel, onWake: @escaping () -> Void, onClosed: @escaping (String) -> Void) {
        close()
        channel = ch
        failed = false
        self.onWake = onWake
        self.onClosed = onClosed
        for s in [ch.inputStream as Stream, ch.outputStream as Stream] {
            s.delegate = self
            s.schedule(in: .main, forMode: .common)
            s.open()
        }
    }

    /// Closes the streams quietly (no `onClosed`): disconnects and resets.
    func close() {
        if let ch = channel {
            for s in [ch.inputStream as Stream, ch.outputStream as Stream] {
                s.delegate = nil
                s.close()
                s.remove(from: .main, forMode: .common)
            }
        }
        channel = nil
        failed = false
        onWake = nil
        onClosed = nil
    }

    /// Hands iOS bytes `from..<upTo` of `data`, as many as the stream takes now. Returns how many it took
    /// (0 = full: wait for `onWake` or a board notify), or -1 if the channel has failed.
    func write(_ data: Data, from: Int, upTo: Int) -> Int {
        guard isOpen, let out = channel?.outputStream else { return -1 }
        var pos = from
        while pos < upTo, out.hasSpaceAvailable {
            let n = data.withUnsafeBytes { raw -> Int in
                let base = raw.bindMemory(to: UInt8.self).baseAddress! + pos
                return out.write(base, maxLength: min(4096, upTo - pos))
            }
            if n < 0 {
                fail("write error: \(out.streamError?.localizedDescription ?? "?")")
                return -1
            }
            if n == 0 { break }
            pos += n
        }
        return pos - from
    }

    private func fail(_ reason: String) {
        guard !failed, channel != nil else { return }
        failed = true
        onClosed?(reason)
        onWake?()  // a parked transfer sees the failure at once
    }

    func stream(_ s: Stream, handle e: Stream.Event) {
        switch e {
        case .hasSpaceAvailable:
            onWake?()
        case .hasBytesAvailable:
            // The board answers on GATT; drain anything that arrives so the channel never backs up.
            guard let input = s as? InputStream else { return }
            var buf = [UInt8](repeating: 0, count: 64)
            while input.hasBytesAvailable, input.read(&buf, maxLength: buf.count) > 0 {}
        case .errorOccurred:
            fail("stream error: \(s.streamError?.localizedDescription ?? "?")")
        case .endEncountered:
            fail("channel ended")
        default:
            break
        }
    }
}
