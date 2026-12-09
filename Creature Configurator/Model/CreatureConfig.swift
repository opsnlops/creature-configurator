import Foundation

/// A creature's personality: what the controller firmware reads from its I2C EEPROM at boot
/// to set up its USB identity and logging.
nonisolated struct CreatureConfig: Hashable, Sendable {

    /// VID 0x2E8A is the Raspberry Pi VID, set aside for Pico-based projects that
    /// don't have a VID of their own from the USB-IF.
    var usbVID: String = "2E8A"
    var usbPID: String = ""
    var versionMajor: Int = 1
    var versionMinor: Int = 0
    var loggingLevel: LogLevel = .info
    var serialNumber: String = ""
    var productName: String = ""
    var manufacturer: String = "April's Creature Workshop"
    var customStrings: [CustomString] = []

    /// A custom string with a stable identity, so SwiftUI can edit and delete rows in place.
    struct CustomString: Identifiable, Hashable, Sendable {
        let id: UUID
        var value: String

        init(_ value: String = "", id: UUID = UUID()) {
            self.id = id
            self.value = value
        }
    }
}

/// Matches `LOG_LEVEL_*` in creature-controller `firmware/src/logging/logging.h`.
nonisolated enum LogLevel: UInt8, CaseIterable, Identifiable, Sendable {
    case fatal = 0
    case error = 1
    case warning = 2
    case info = 3
    case debug = 4
    case verbose = 5

    var id: UInt8 { rawValue }

    var name: String {
        switch self {
        case .fatal: "Fatal"
        case .error: "Error"
        case .warning: "Warning"
        case .info: "Info"
        case .debug: "Debug"
        case .verbose: "Verbose"
        }
    }
}
