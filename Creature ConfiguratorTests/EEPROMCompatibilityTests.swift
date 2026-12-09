import Foundation
import Testing
@testable import Creature_Configurator

/// Byte-exact images that other things depend on: the firmware docs, the chip burned during
/// hardware testing, and `.bin` files saved by the 1.x app.
@Suite("EEPROM compatibility")
struct EEPROMCompatibilityTests {

    /// The example in creature-controller `firmware/docs/i2c-eeprom-programmer.md`.
    static let firmwareDocsExample: [UInt8] =
        [0x48, 0x4F, 0x50, 0x21, 0x06, 0x66, 0x00, 0x20, 0x01, 0x00, 0x03]
        + [0x06] + Array("CC0001".utf8)
        + [0x0A] + Array("Red Dragon".utf8)
        + [0x03] + Array("ACW".utf8)
        + [0xFF]

    /// What the app burned onto a real chip on 2026-12-08 (read back with the programmer's `V`).
    static let burnedBeaky: [UInt8] = [
        0x48, 0x4F, 0x50, 0x21, 0x2E, 0x8A, 0x00, 0x01, 0x01, 0x00, 0x03, 0x06, 0x43, 0x43, 0x30, 0x30,
        0x30, 0x31, 0x05, 0x42, 0x65, 0x61, 0x6B, 0x79, 0x19, 0x41, 0x70, 0x72, 0x69, 0x6C, 0x27, 0x73,
        0x20, 0x43, 0x72, 0x65, 0x61, 0x74, 0x75, 0x72, 0x65, 0x20, 0x57, 0x6F, 0x72, 0x6B, 0x73, 0x68,
        0x6F, 0x70,
    ]

    @Test func readsTheFirmwareDocsExample() throws {
        let config = try EEPROMImage.decode(Self.firmwareDocsExample)
        #expect(config.usbVID == "0666")
        #expect(config.usbPID == "0020")
        #expect(config.versionMajor == 1 && config.versionMinor == 0)
        #expect(config.loggingLevel == .info)
        #expect(config.serialNumber == "CC0001")
        #expect(config.productName == "Red Dragon")
        #expect(config.manufacturer == "ACW")
        #expect(config.customStrings.isEmpty)
    }

    @Test func encodesTheBurnedImageExactly() throws {
        var config = CreatureConfig()
        config.usbPID = "0001"
        config.serialNumber = "CC0001"
        config.productName = "Beaky"
        #expect(try EEPROMImage.encode(config) == Self.burnedBeaky)
    }

    /// The 1.x app wrote the same layout, so its `.bin` files must open unchanged. This one has
    /// custom strings and a lowercase-looking VID/PID that the old encoder stored as bytes.
    @Test func reads1xFilesWithCustomStrings() throws {
        let legacy: [UInt8] =
            [0x48, 0x4F, 0x50, 0x21, 0xAB, 0xCD, 0x12, 0x34, 0x02, 0x07, 0x05]
            + [0x02] + Array("S1".utf8)
            + [0x04] + Array("Mngo".utf8)
            + [0x03] + Array("ACW".utf8)
            + [0x04] + Array("left".utf8)
            + [0x05] + Array("right".utf8)
        let config = try EEPROMImage.decode(legacy)
        #expect(config.usbVID == "ABCD")
        #expect(config.usbPID == "1234")
        #expect(config.versionMajor == 2 && config.versionMinor == 7)
        #expect(config.loggingLevel == .verbose)
        #expect(config.customStrings.map(\.value) == ["left", "right"])
        #expect(try EEPROMImage.encode(config) == legacy)
    }

    @Test func erasedRequiredFieldsReadAsEmpty() throws {
        // A chip where only the header was written: every length byte is 0xFF.
        let bytes = Array(Self.burnedBeaky[0..<11]) + [UInt8](repeating: 0xFF, count: 49)
        let config = try EEPROMImage.decode(bytes)
        #expect(config.serialNumber.isEmpty)
        #expect(config.productName.isEmpty)
        #expect(config.manufacturer.isEmpty)
    }

    @Test func rejectsUnknownLogLevels() {
        var bytes = Self.burnedBeaky
        bytes[10] = 9
        #expect(throws: EEPROMImageError.unknownLogLevel(9)) { try EEPROMImage.decode(bytes) }
    }

    @Test func clampsOutOfRangeVersionsInsteadOfCrashing() {
        var config = CreatureConfig()
        config.versionMajor = 300
        config.versionMinor = -4
        let bytes = EEPROMImage.unvalidatedBytes(config)
        #expect(bytes[8] == 255)
        #expect(bytes[9] == 0)
    }
}

@Suite("Firmware limits")
struct FirmwareLimitTests {

    /// Valid required strings that end at exactly `byteCount`. Header (11) + three length bytes (3) = 14.
    private func config(endingAt byteCount: Int) -> CreatureConfig {
        var config = CreatureConfig()
        config.usbPID = "0001"
        var remaining = byteCount - 14
        let serial = min(EEPROMLayout.maxSerialLength, remaining)
        remaining -= serial
        let product = min(EEPROMLayout.maxProductLength, remaining)
        remaining -= product
        config.serialNumber = String(repeating: "S", count: serial)
        config.productName = String(repeating: "P", count: product)
        config.manufacturer = String(repeating: "M", count: remaining)
        return config
    }

    @Test func sixtyBytesFitsTheBootRead() throws {
        let config = config(endingAt: 60)
        #expect(EEPROMImage.unvalidatedBytes(config).count == 60)
        #expect(EEPROMImage.validate(config).isEmpty)
    }

    @Test func sixtyOneBytesDoesNot() {
        let config = config(endingAt: 61)
        #expect(EEPROMImage.validate(config).contains { $0.field == .image && $0.severity == .error })
    }

    @Test(arguments: [
        (ValidationIssue.Field.serialNumber, EEPROMLayout.maxSerialLength),
        (.productName, EEPROMLayout.maxProductLength),
        (.manufacturer, EEPROMLayout.maxManufacturerLength),
    ])
    func descriptorLengthLimitIsInclusive(field: ValidationIssue.Field, limit: Int) {
        func issues(length: Int) -> [ValidationIssue] {
            var config = CreatureConfig()
            config.usbPID = "0001"
            config.serialNumber = "S"
            config.productName = "P"
            config.manufacturer = "M"
            let value = String(repeating: "x", count: length)
            switch field {
            case .serialNumber: config.serialNumber = value
            case .productName: config.productName = value
            default: config.manufacturer = value
            }
            return EEPROMImage.validate(config).filter { $0.field == field }
        }
        #expect(issues(length: limit).isEmpty)
        #expect(!issues(length: limit + 1).isEmpty)
    }

    @Test(arguments: ["2E8A", "0000", "ffff", "AbC1"])
    func acceptsHexIDs(_ id: String) {
        var config = CreatureConfig()
        config.usbVID = id
        #expect(!EEPROMImage.validate(config).contains { $0.field == .vid })
    }

    @Test(arguments: ["", "2E8", "2E8A0", "0x2E", "GGGG", " 2E8"])
    func rejectsBadHexIDs(_ id: String) {
        var config = CreatureConfig()
        config.usbVID = id
        #expect(EEPROMImage.validate(config).contains { $0.field == .vid })
    }

    @Test(arguments: ["Café", "Bea\nky", "鸟"])
    func descriptorStringsMustBePlainASCII(_ name: String) {
        var config = CreatureConfig()
        config.productName = name
        #expect(EEPROMImage.validate(config).contains { $0.field == .productName })
    }

    @Test func customStringsCanBeUTF8AndUpTo254Bytes() throws {
        var config = CreatureConfig()
        config.usbPID = "0001"
        config.serialNumber = "S"
        config.productName = "P"
        config.manufacturer = "M"
        config.customStrings = [.init(String(repeating: "é", count: 127))] // 254 bytes
        #expect(!EEPROMImage.validate(config).contains { $0.severity == .error })
        config.customStrings = [.init(String(repeating: "x", count: 255))]
        #expect(EEPROMImage.validate(config).contains { $0.severity == .error })
    }

    @Test func imagesMustStayClearOfTheOdometer() {
        var config = CreatureConfig()
        config.usbPID = "0001"
        config.serialNumber = "S"
        config.productName = "P"
        config.manufacturer = "M"
        // 129 strings of 254 bytes (255 with the length byte) = 32,895 bytes, past the 32,512 limit.
        config.customStrings = (0..<129).map { _ in .init(String(repeating: "x", count: 254)) }
        let errors = EEPROMImage.validate(config).filter { $0.field == .image && $0.severity == .error }
        #expect(errors.contains { $0.message.contains("\(EEPROMLayout.maxImageSize)") })
    }
}
