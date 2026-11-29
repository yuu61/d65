#if os(macOS)
import CoreGraphics
import D65Display
import Foundation
import IOKit

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(
    _ service: CFTypeRef,
    _ chipAddress: UInt32,
    _ offset: UInt32,
    _ buffer: UnsafeMutableRawPointer,
    _ size: UInt32,
) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(
    _ service: CFTypeRef,
    _ chipAddress: UInt32,
    _ dataAddress: UInt32,
    _ buffer: UnsafeMutableRawPointer,
    _ size: UInt32,
) -> IOReturn

private final class AVDDCTransport: DDCTransport, @unchecked Sendable {
    let service: CFTypeRef

    init(service: CFTypeRef) {
        self.service = service
    }

    func write(_ packet: [UInt8]) -> Bool {
        var packet = packet
        return packet.withUnsafeMutableBytes { buffer in
            // Only an empty packet has no address, and there is nothing to send then.
            guard let address = buffer.baseAddress else {
                return false
            }
            return IOAVServiceWriteI2C(service, 0x37, 0x51, address, UInt32(buffer.count)) == 0
        }
    }

    func read(count: Int) -> [UInt8]? {
        var reply = [UInt8](repeating: 0, count: count)
        let succeeded = reply.withUnsafeMutableBytes { buffer in
            // Only a zero-byte reply has no address, and there is nothing to read then.
            guard let address = buffer.baseAddress else {
                return false
            }
            return IOAVServiceReadI2C(service, 0x37, 0, address, UInt32(buffer.count)) == 0
        }
        return succeeded ? reply : nil
    }
}

extension DDCRegistry {
    /// The process-wide registry over Apple silicon's external `DCPAVServiceProxy` endpoints,
    /// invalidated by CoreGraphics on every display reconfiguration.
    public static let shared: DDCRegistry = {
        let registry = DDCRegistry(enumerate: avServiceCandidates) { id in
            EDIDIdentity(
                vendor: CGDisplayVendorNumber(id),
                product: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id),
            )
        }
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            guard !flags.contains(.beginConfigurationFlag), let context else {
                return
            }
            Unmanaged<DDCRegistry>.fromOpaque(context).takeUnretainedValue().invalidate()
        }, Unmanaged.passUnretained(registry).toOpaque())
        return registry
    }()

    private static func avServiceCandidates() -> [DDCCandidate] {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) ==
            KERN_SUCCESS
        else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var candidates: [DDCCandidate] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            var entryID: UInt64 = 0
            guard
                location == "External", IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS,
                let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue()
            else {
                continue
            }
            var edid = [UInt8](repeating: 0, count: 128)
            let edidRead = edid.withUnsafeMutableBytes { buffer in
                // The 128-byte block above always has an address.
                guard let address = buffer.baseAddress else {
                    return false
                }
                return IOAVServiceReadI2C(service, 0x50, 0, address, 128) == 0
            }
            guard edidRead, let identity = EDIDIdentity(edid: edid) else {
                continue
            }
            let transport = AVDDCTransport(service: service)
            candidates.append(DDCCandidate(entryID: entryID, edid: identity) { transport })
        }
        return candidates
    }
}

public extension DDCDisplay {
    /// The shared, serialized endpoint for a display, matched by EDID and cached by `DDCRegistry.shared`.
    static func matching(displayID: CGDirectDisplayID) -> DDCDisplay? {
        DDCRegistry.shared.display(for: displayID)
    }
}
#endif
