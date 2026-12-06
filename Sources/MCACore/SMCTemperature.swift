import Foundation
import IOKit

/// CPU temperature from the AppleSMC user client.
///
/// The SMC ABI is a fixed 80-byte struct. Swift struct layout is not a
/// guarantee, so this builds the buffer at explicit byte offsets instead of
/// declaring a mirrored struct. Offsets verified against smctemp's
/// `SmcKeyData_t`: key 0, keyInfo.dataSize 28, keyInfo.dataType 32, result 40,
/// data8 42, data32 44, bytes 48.
///
/// Apple Silicon exposes temperatures as `flt ` (4-byte little-endian float)
/// on model-specific keys; Intel Macs use `sp78` fixed point. The initialiser
/// probes a candidate list and caches the first key that returns a plausible
/// value, so a missing key is a nil sensor rather than a crash.
public final class SMCTemperature: TemperatureReading, @unchecked Sendable {
    private static let kernelIndex: UInt32 = 2
    private static let readBytes: UInt8 = 5
    private static let readKeyInfo: UInt8 = 9
    private static let structSize = 80
    private static let offsetKeyInfoSize = 28
    private static let offsetKeyInfoType = 32
    private static let offsetResult = 40
    private static let offsetData8 = 42
    private static let offsetBytes = 48

    /// CPU proximity/die sensors, newest Apple Silicon first. Intel keys are
    /// harmless probes that return "not found" on Apple Silicon.
    private static let candidates = [
        "Tp09", "Tp0D", "Tp0E", "Tp05", "Tp01", "Tp08", "Tp0C", "Tp00", "Tp04",
        "TC0P", "TC0D", "TCPU",
    ]

    private var connection: io_connect_t = 0
    private var key: String?
    private var keyValue: UInt32 = 0
    private var dataSize: UInt32 = 0
    private var dataType: String = ""
    private let lock = NSLock()

    public init?() {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSMC")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var opened: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &opened) == KERN_SUCCESS,
              opened != 0 else {
            return nil
        }
        connection = opened

        for candidate in Self.candidates {
            guard let info = keyInfo(for: candidate),
                  info.size == 2 || info.size == 4,
                  let value = read(candidate, size: info.size),
                  value.isFinite,
                  value > 0,
                  value < 130
            else { continue }
            key = candidate
            keyValue = Self.pack(candidate)
            dataSize = info.size
            dataType = info.type
            break
        }

        guard key != nil else {
            IOServiceClose(connection)
            connection = 0
            return nil
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    public var sensorKey: String? {
        lock.lock()
        defer { lock.unlock() }
        return key
    }

    public func celsius() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard connection != 0, let key else { return nil }
        return readLocked(key, size: dataSize, type: dataType)
    }

    // MARK: - SMC calls

    private func keyInfo(for key: String) -> (size: UInt32, type: String)? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        Self.writeU32(Self.pack(key), at: 0, into: &input)
        input[Self.offsetData8] = Self.readKeyInfo
        guard let output = call(&input),
              output[Self.offsetResult] == 0
        else { return nil }
        let size = Self.readU32(output, at: Self.offsetKeyInfoSize)
        let type = Self.fourChar(Self.readU32(output, at: Self.offsetKeyInfoType))
        guard size > 0 else { return nil }
        return (size, type)
    }

    private func read(_ key: String, size: UInt32) -> Double? {
        guard let info = keyInfo(for: key) else { return nil }
        return readLocked(key, size: size, type: info.type)
    }

    private func readLocked(_ key: String, size: UInt32, type: String) -> Double? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        Self.writeU32(Self.pack(key), at: 0, into: &input)
        input[Self.offsetData8] = Self.readBytes
        Self.writeU32(size, at: Self.offsetKeyInfoSize, into: &input)
        guard let output = call(&input),
              output[Self.offsetResult] == 0
        else { return nil }

        let bytes = Array(output[Self.offsetBytes ..< Self.offsetBytes + Int(size)])
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = Self.readU32(bytes, at: 0)
            return Double(Float(bitPattern: bits))
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            return Double(raw) / 256
        default:
            return nil
        }
    }

    /// The kernel expects the four-character code packed big-endian (SMC key
    /// "Tp09" becomes 0x54703039). The buffer then stores that UInt32 in the
    /// host's little-endian byte order, which is what the C struct does.
    private static func pack(_ key: String) -> UInt32 {
        let bytes = Array(key.utf8)
        guard bytes.count == 4 else { return 0 }
        return UInt32(bytes[0]) << 24
            | UInt32(bytes[1]) << 16
            | UInt32(bytes[2]) << 8
            | UInt32(bytes[3])
    }

    private static func fourChar(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private func call(_ input: inout [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outputSize = Self.structSize
        let result = input.withUnsafeBytes { inputPointer in
            output.withUnsafeMutableBytes { outputPointer in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelIndex,
                    inputPointer.baseAddress,
                    Self.structSize,
                    outputPointer.baseAddress,
                    &outputSize
                )
            }
        }
        guard result == KERN_SUCCESS, outputSize == Self.structSize else { return nil }
        return output
    }

    private static func writeU32(_ value: UInt32, at offset: Int, into buffer: inout [UInt8]) {
        withUnsafeBytes(of: value) { raw in
            for index in 0 ..< 4 {
                buffer[offset + index] = raw[index]
            }
        }
    }

    private static func readU32(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= buffer.count else { return 0 }
        return UInt32(buffer[offset])
            | UInt32(buffer[offset + 1]) << 8
            | UInt32(buffer[offset + 2]) << 16
            | UInt32(buffer[offset + 3]) << 24
    }
}
