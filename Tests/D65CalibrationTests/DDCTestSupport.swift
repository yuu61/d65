import D65Display
import Foundation

final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 100

    var now: TimeInterval {
        lock.withLock { time }
    }

    var timing: DDCTiming {
        DDCTiming(sleep: { [self] in advance($0) }, now: { [self] in now })
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { time += max(0, seconds) }
    }
}

/// A DDC/CI monitor on a fake I2C bus: validates request checksums, answers Get VCP, applies Set VCP,
/// serves the capabilities string in 32-byte chunks, and notices packets from interleaved exchanges.
final class FakeMonitor: DDCTransport, @unchecked Sendable {
    let capabilities: [UInt8]
    var capabilitiesSeed: UInt8 = 0x6E ^ 0x51
    var capabilitiesOffsetSkew: UInt16 = 0
    var failingReads = 0
    var clock: VirtualClock?
    private(set) var interleaved = 0
    private(set) var writeTimes: [TimeInterval] = []
    private(set) var readTimes: [TimeInterval] = []
    private(set) var capabilityRequests = 0

    private let lock = NSLock()
    private var values: [UInt8: (current: UInt16, maximum: UInt16)]
    private var reply: [UInt8]?
    private var lastWriter: Thread?

    init(values: [UInt8: (UInt16, UInt16)] = [:], capabilities: String = "") {
        self.values = values.mapValues { (current: $0.0, maximum: $0.1) }
        self.capabilities = Array(capabilities.utf8)
    }

    static func frame(_ payload: [UInt8]) -> [UInt8] {
        let bytes: [UInt8] = [0x6E, 0x80 | UInt8(payload.count)] + payload
        return bytes + [bytes.reduce(0x50, ^)]
    }

    func value(_ code: UInt8) -> UInt16? {
        lock.withLock { values[code]?.current }
    }

    func setFailingReads(_ count: Int) {
        lock.withLock { failingReads = count }
    }

    func write(_ packet: [UInt8]) -> Bool {
        lock.withLock {
            writeTimes.append(clock?.now ?? 0)
            lastWriter = Thread.current
            reply = nil
            guard packet.count >= 3, Int(packet[0] & 0x7F) == packet.count - 2 else {
                return false
            }
            let body = Array(packet.dropLast())
            let opcode = packet[1]
            let seed: UInt8 = opcode == 0x01 ? 0x6E : opcode == 0xF3 ? capabilitiesSeed : 0x6E ^ 0x51
            guard body.reduce(seed, ^) == packet.last else {
                return true
            } // acked on the bus, ignored by the monitor
            switch opcode {
            case 0x01:
                let code = packet[2]
                if let value = values[code] {
                    reply = Self.frame([
                        0x02,
                        0x00,
                        code,
                        0x00,
                        UInt8(value.maximum >> 8),
                        UInt8(value.maximum & 255),
                        UInt8(value.current >> 8),
                        UInt8(value.current & 255),
                    ])
                } else {
                    reply = Self.frame([0x02, 0x01, code, 0, 0, 0, 0, 0])
                }

            case 0x03:
                let code = packet[2], value = UInt16(packet[3]) << 8 | UInt16(packet[4])
                if values[code] != nil {
                    values[code]!.current = value
                }

            case 0xF3:
                capabilityRequests += 1
                let offset = Int(UInt16(packet[2]) << 8 | UInt16(packet[3]))
                let chunk = Array(capabilities.dropFirst(offset).prefix(32))
                let reported = UInt16(offset) &+ capabilitiesOffsetSkew
                reply = Self.frame([0xE3, UInt8(reported >> 8), UInt8(reported & 255)] + chunk)

            default:
                break
            }
            return true
        }
    }

    func read(count: Int) -> [UInt8]? {
        lock.withLock {
            readTimes.append(clock?.now ?? 0)
            if lastWriter !== Thread.current {
                interleaved += 1
            }
            if failingReads > 0 {
                failingReads -= 1
                return nil
            }
            guard let reply else {
                return [UInt8](repeating: 0x5A, count: count)
            } // garbage on the bus
            return Array((reply + [UInt8](repeating: 0, count: max(0, count - reply.count))).prefix(count))
        }
    }
}
