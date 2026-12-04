import CoreBluetooth
import Foundation
import UIKit

/// PROTOTYPE (branch spike/l2cap, throwaway). Question: with the app in the background, does an L2CAP
/// channel move a 30 KB cover faster than GATT writes (~13-16 KB/s, owner's tests 2026-12-04)?
/// Talks only to the spike firmware (`spike/l2cap-board`, advertises "L2CAP Spike"), with its own central,
/// so the real `BLEManager` is untouched. Each round: u32 LE length + 30,000 bytes into the channel's
/// output stream; the board answers 0xAC + u32 LE ms (its receive time), then the next round starts at once,
/// so rounds keep going after the phone is locked. Settings > Advanced > L2CAP test.
final class L2CAPSpike: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, StreamDelegate {
    static let psm: CBL2CAPPSM = 150
    static let serviceUUID = CBUUID(string: "dcbc7255-1e9e-49a0-a360-b0430b6c6905")
    /// Round-done (0xAC + u32 ms) and a 450 ms heartbeat (0x48), as GATT notifies: those wake a suspended
    /// app; data on the L2CAP channel does not (build 133: rounds stopped while the phone was locked).
    static let notifyUUID = CBUUID(string: "a3c87500-8ed3-4bdf-8a39-a01bebede295")
    static let roundBytes = 30_000
    static let rounds = 150  // ~60 s: long enough to outlast the few seconds iOS gives a freshly closed app

    @Published private(set) var lines: [String] = []
    @Published private(set) var running = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var channel: CBL2CAPChannel?
    private let payload = Data((0..<L2CAPSpike.roundBytes).map { _ in UInt8.random(in: 0...255) })
    private var sendBuf = Data()
    private var sendOffset = 0
    private var round = 0
    private var roundStart: CFAbsoluteTime = 0
    private var inBuf = [UInt8]()
    private var fgKBs = [Double]()
    private var bgKBs = [Double]()
    private var heartbeats = 0

    func start() {
        guard !running else { return }
        running = true
        round = 0
        fgKBs = []
        bgKBs = []
        say("starting: scanning for 'L2CAP Spike' (flash the spike firmware first)")
        if let c = central, c.state == .poweredOn { scan() } else { central = CBCentralManager(delegate: self, queue: nil) }
    }

    func stop() {
        running = false
        closeChannel()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        say("stopped")
    }

    private func say(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        lines.append("\(f.string(from: Date()))  \(s)")
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    private var bg: Bool { UIApplication.shared.applicationState != .active }

    private var seen = Set<UUID>()

    /// Any device, matched by name or service: name + 128-bit UUID + flags overflow the 31-byte advert, so
    /// the board may advertise only one of them (build 131 found nothing in 70 s).
    private func scan() {
        seen = []
        central?.scanForPeripherals(withServices: nil)
    }

    // MARK: Central

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        say("bluetooth state \(c.state.rawValue)")
        if c.state == .poweredOn, running, peripheral == nil { scan() }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard name.contains("L2CAP") || uuids.contains(Self.serviceUUID) else {
            if seen.insert(p.identifier).inserted, seen.count % 10 == 1 {
                say("scanning: \(seen.count) other devices seen, no 'L2CAP Spike' yet")
            }
            return
        }
        c.stopScan()
        peripheral = p
        p.delegate = self
        say("found \(p.name ?? "?") rssi \(RSSI), connecting")
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        say("connected, subscribing to the board's notifies")
        p.discoverServices([Self.serviceUUID])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = p.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            say("service not found: \(error?.localizedDescription ?? "?")")
            return
        }
        p.discoverCharacteristics([Self.notifyUUID], for: svc)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
        guard let ch = svc.characteristics?.first(where: { $0.uuid == Self.notifyUUID }) else {
            say("notify characteristic not found (old spike firmware?)")
            return
        }
        p.setNotifyValue(true, for: ch)
        say("subscribed, opening L2CAP PSM \(Self.psm)")
        p.openL2CAPChannel(Self.psm)
    }

    /// Board notifies: round done, or the heartbeat. Each one runs a suspended app for a moment, so also
    /// hand iOS more of the round here.
    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let v = ch.value, let first = v.first else { return }
        if first == 0xAC, v.count >= 5 {
            let b = [UInt8](v)
            let boardMs = UInt32(b[1]) | UInt32(b[2]) << 8 | UInt32(b[3]) << 16 | UInt32(b[4]) << 24
            roundFinished(boardMs: Int(boardMs))
        } else {
            heartbeats += 1
            pump()
        }
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        say("connect failed: \(error?.localizedDescription ?? "?")")
        peripheral = nil
        if running { scan() }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        say("disconnected\(error.map { ": \($0.localizedDescription)" } ?? "")")
        closeChannel()
        peripheral = nil
        if running {
            summary()
            running = false
        }
    }

    // MARK: Channel

    func peripheral(_ p: CBPeripheral, didOpen ch: CBL2CAPChannel?, error: Error?) {
        guard let ch, error == nil else {
            say("L2CAP open failed: \(error?.localizedDescription ?? "?")")
            return
        }
        channel = ch
        for s in [ch.inputStream as Stream, ch.outputStream as Stream] {
            s.delegate = self
            s.schedule(in: .main, forMode: .common)
            s.open()
        }
        say("L2CAP channel open. Lock the phone or go home now: \(Self.rounds) rounds of \(Self.roundBytes / 1000) KB follow")
        beginRound()
    }

    private func closeChannel() {
        for s in [channel?.inputStream as Stream?, channel?.outputStream as Stream?].compactMap({ $0 }) {
            s.close()
            s.remove(from: .main, forMode: .common)
        }
        channel = nil
    }

    private func beginRound() {
        guard running, channel != nil else { return }
        round += 1
        var n = UInt32(payload.count).littleEndian
        sendBuf = Data(bytes: &n, count: 4) + payload
        sendOffset = 0
        roundStart = CFAbsoluteTimeGetCurrent()
        pump()
    }

    /// Hands iOS as much of this round as the output stream takes now; iOS sends it on its own.
    private func pump() {
        guard let out = channel?.outputStream else { return }
        while sendOffset < sendBuf.count, out.hasSpaceAvailable {
            let n = sendBuf.withUnsafeBytes { raw -> Int in
                let base = raw.bindMemory(to: UInt8.self).baseAddress! + sendOffset
                return out.write(base, maxLength: min(4096, sendBuf.count - sendOffset))
            }
            if n <= 0 { break }
            sendOffset += n
        }
    }

    func stream(_ s: Stream, handle e: Stream.Event) {
        switch e {
        case .hasSpaceAvailable:
            pump()
        case .hasBytesAvailable:
            guard let input = s as? InputStream else { return }
            var buf = [UInt8](repeating: 0, count: 64)
            while input.hasBytesAvailable {
                let n = input.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                inBuf += buf[0..<n]
            }
            inBuf.removeAll()  // the board answers by notify now
        case .errorOccurred:
            say("stream error: \(s.streamError?.localizedDescription ?? "?")")
        case .endEncountered:
            say("stream ended")
        default:
            break
        }
    }

    private func roundFinished(boardMs: Int) {
        let appMs = Int((CFAbsoluteTimeGetCurrent() - roundStart) * 1000)
        let kbs = boardMs > 0 ? Double(Self.roundBytes) / 1024 / (Double(boardMs) / 1000) : 0
        if bg { bgKBs.append(kbs) } else { fgKBs.append(kbs) }
        say(String(format: "round %d: board %d ms (%.0f KB/s), app %d ms%@", round, boardMs, kbs, appMs, bg ? ", bg" : ""))
        if round >= Self.rounds {
            summary()
            stop()
        } else {
            beginRound()
        }
    }

    private func summary() {
        func avg(_ a: [Double]) -> String {
            a.isEmpty ? "-" : String(format: "%.0f KB/s (%d rounds)", a.reduce(0, +) / Double(a.count), a.count)
        }
        say("SUMMARY app open: \(avg(fgKBs)); app closed: \(avg(bgKBs))")
    }
}
