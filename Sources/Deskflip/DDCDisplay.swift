import Foundation
import IOKit
import os

/// An external display that takes DDC/CI commands over its video cable, the channel a
/// display offers for changing the settings in its on-screen menu.
///
/// Apple silicon Macs reach that channel through `IOAVService`, a private part of IOKit
/// that is loaded at runtime. Intel Macs use a different interface and are not supported.
final class DDCDisplay: @unchecked Sendable {
    /// The VCP code for the speaker volume.
    static let volume: UInt8 = 0x62

    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private typealias TransferI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private struct API {
        let create: Create
        let copyEDID: CopyEDID
        let read: TransferI2C
        let write: TransferI2C
    }

    /// The private functions, loaded once. `nil` if any of them is missing.
    private static let api: API? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let create = dlsym(handle, "IOAVServiceCreateWithService"),
              let copyEDID = dlsym(handle, "IOAVServiceCopyEDID"),
              let read = dlsym(handle, "IOAVServiceReadI2C"),
              let write = dlsym(handle, "IOAVServiceWriteI2C")
        else {
            logger.error("IOAVService is missing, display volume is unavailable")
            return nil
        }
        return API(
            create: unsafeBitCast(create, to: Create.self),
            copyEDID: unsafeBitCast(copyEDID, to: CopyEDID.self),
            read: unsafeBitCast(read, to: TransferI2C.self),
            write: unsafeBitCast(write, to: TransferI2C.self)
        )
    }()

    private static let logger = Logger(subsystem: "io.github.ardakyncu.deskflip", category: "DDCDisplay")

    /// Whether this Mac can talk to displays at all.
    static var isSupported: Bool {
        #if arch(arm64)
        api != nil
        #else
        false
        #endif
    }

    /// One queue for all displays. Commands block for tens of milliseconds, and a display
    /// answers garbage when two of them overlap.
    private static let queue = DispatchQueue(label: "io.github.ardakyncu.deskflip.ddc", qos: .userInitiated)

    /// The 7-bit I²C address every display listens on for DDC/CI.
    private static let chipAddress: UInt32 = 0x37
    /// The address the host writes to and reads from, which also names the host as the sender.
    private static let dataAddress: UInt32 = 0x51
    /// A checksum XORs the message with the two addresses on the bus: for a request the
    /// display's (0x6E) and the host's, for a reply a host address of 0x50.
    private static let requestChecksumSeed: UInt8 = 0x6E ^ 0x51
    private static let replyChecksumSeed: UInt8 = 0x50
    /// Displays need up to 50 ms to act on a command or to prepare a reply.
    private static let settleTime: useconds_t = 50_000

    private let api: API
    private let service: CFTypeRef

    private init(api: API, service: CFTypeRef) {
        self.api = api
        self.service = service
    }

    // MARK: - Finding a display

    /// Finds the display that plays the sound of an audio device.
    ///
    /// macOS names a display's audio device after its EDID, so the two can be matched.
    /// If nothing matches and only one external display is connected, that one is used.
    static func find(audioDeviceUID: String) async -> DDCDisplay? {
        await withCheckedContinuation { continuation in
            queue.async {
                let displays = externalDisplays()
                let match = displays.first { $0.identifier == audioDeviceUID }?.display
                continuation.resume(returning: match ?? (displays.count == 1 ? displays[0].display : nil))
            }
        }
    }

    private static func externalDisplays() -> [(display: DDCDisplay, identifier: String?)] {
        guard let api else { return [] }

        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("DCPAVServiceProxy")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var displays: [(DDCDisplay, String?)] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            // The other location is "Embedded", the built-in display.
            guard location == "External", let service = api.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else {
                continue
            }
            let display = DDCDisplay(api: api, service: service)
            displays.append((display, display.identifier()))
        }
        return displays
    }

    /// Builds the identifier macOS derives from the EDID: the manufacturer and product,
    /// then the manufacture date and display parameters. The serial number is left out.
    private func identifier() -> String? {
        var data: Unmanaged<CFData>?
        guard api.copyEDID(service, &data) == kIOReturnSuccess, let edid = data?.takeRetainedValue() as Data?,
              edid.count >= 24
        else { return nil }
        let hex = { (range: Range<Int>) in edid[range].map { String(format: "%02X", $0) }.joined() }
        return "\(hex(8..<12))-0000-0000-\(hex(16..<18))-\(hex(18..<24))"
    }

    // MARK: - Reading and writing

    /// Reads the current and the maximum value of a VCP code. `nil` if the display does not answer.
    func read(_ code: UInt8) async -> (current: Int, maximum: Int)? {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: self.readSync(code)) }
        }
    }

    /// Sets a VCP code. Returns `false` if the command could not be sent.
    @discardableResult
    func write(_ code: UInt8, value: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: self.writeSync(code, value: value)) }
        }
    }

    private func readSync(_ code: UInt8) -> (current: Int, maximum: Int)? {
        // Length, "get VCP feature", the code, checksum.
        var request: [UInt8] = [0x82, 0x01, code]
        request.append(request.reduce(Self.requestChecksumSeed, ^))

        // A display that is busy answers with an empty message, so ask a few times.
        for _ in 0..<5 {
            guard api.write(service, Self.chipAddress, Self.dataAddress, &request, UInt32(request.count)) == kIOReturnSuccess
            else { return nil }
            usleep(Self.settleTime)

            // Sender, length, "VCP reply", result, the code, type, maximum, current, checksum.
            var reply = [UInt8](repeating: 0, count: 11)
            let result = api.read(service, Self.chipAddress, Self.dataAddress, &reply, UInt32(reply.count))
            guard result == kIOReturnSuccess, reply.dropLast().reduce(Self.replyChecksumSeed, ^) == reply[10],
                  reply[2] == 0x02, reply[4] == code
            else {
                usleep(Self.settleTime)
                continue
            }

            guard reply[3] == 0 else {
                Self.logger.info("The display does not support VCP code \(code)")
                return nil
            }
            return (current: Int(reply[8]) << 8 | Int(reply[9]), maximum: Int(reply[6]) << 8 | Int(reply[7]))
        }
        Self.logger.info("The display did not answer a request for VCP code \(code)")
        return nil
    }

    private func writeSync(_ code: UInt8, value: Int) -> Bool {
        // Length, "set VCP feature", the code, the value, checksum.
        var request: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        request.append(request.reduce(Self.requestChecksumSeed, ^))
        let result = api.write(service, Self.chipAddress, Self.dataAddress, &request, UInt32(request.count))
        usleep(Self.settleTime)
        return result == kIOReturnSuccess
    }
}
