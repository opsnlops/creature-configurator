import Foundation
import IOKit

/// A USB serial port found in the I/O Registry.
nonisolated struct SerialDevice: Identifiable, Hashable, Sendable {
    /// The `/dev/cu.*` path. Callout devices open without waiting for carrier detect.
    let path: String
    let vendorID: Int?
    let productID: Int?
    let productName: String?
    let serialNumber: String?

    var id: String { path }

    /// The I2C EEPROM programmer firmware in creature-controller `firmware/src/programmer/usb_descriptors.c`.
    static let programmerVendorID = 0x0666
    static let programmerProductID = 0x0010

    var isProgrammer: Bool {
        vendorID == Self.programmerVendorID && productID == Self.programmerProductID
    }

    var displayName: String {
        let name = productName ?? URL(fileURLWithPath: path).lastPathComponent
        if let serialNumber, !serialNumber.isEmpty { return "\(name) (\(serialNumber))" }
        return name
    }
}

nonisolated enum SerialPortDiscovery {

    /// Every USB serial port currently attached, programmers first.
    static func scan() -> [SerialDevice] {
        guard let matching = IOServiceMatching("IOSerialBSDClient") else { return [] }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var devices: [SerialDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }

            guard let path = property(service, "IOCalloutDevice") as? String else { continue }
            let vendorID = ancestorProperty(service, "idVendor") as? Int
            // Only USB devices; skips Bluetooth-Incoming-Port, debug-console and friends.
            guard vendorID != nil else { continue }

            devices.append(SerialDevice(
                path: path,
                vendorID: vendorID,
                productID: ancestorProperty(service, "idProduct") as? Int,
                productName: ancestorProperty(service, "USB Product Name") as? String
                    ?? ancestorProperty(service, "kUSBProductString") as? String,
                serialNumber: ancestorProperty(service, "USB Serial Number") as? String
                    ?? ancestorProperty(service, "kUSBSerialNumberString") as? String
            ))
        }

        return devices.sorted { lhs, rhs in
            if lhs.isProgrammer != rhs.isProgrammer { return lhs.isProgrammer }
            return lhs.path < rhs.path
        }
    }

    private static func property(_ service: io_object_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func ancestorProperty(_ service: io_object_t, _ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
    }
}
