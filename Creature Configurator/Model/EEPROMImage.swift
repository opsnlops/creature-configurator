import Foundation

/// The limits the controller firmware puts on a personality image. Each one comes from
/// creature-controller's `firmware/` tree; keep them in step with it.
nonisolated enum EEPROMLayout {
    static let magic: [UInt8] = Array("HOP!".utf8)

    /// Magic (4) + VID (2) + PID (2) + version (2) + logging level (1).
    static let headerSize = 11

    /// `read_eeprom_and_configure()` in `src/device/eeprom.c` reads only this many bytes at boot.
    /// The serial, product and manufacturer strings must end inside it or parsing fails and
    /// the controller falls back to its default USB identity.
    static let bootReadSize = 60

    /// `usb_serial[16]`, `usb_product[16]` and `usb_manufacturer[32]` in `src/usb/usb_descriptors.c`,
    /// less one byte for the NUL terminator.
    static let maxSerialLength = 15
    static let maxProductLength = 15
    static let maxManufacturerLength = 31

    /// A length byte of 0xFF reads as erased EEPROM, so the longest usable string is 254 bytes.
    static let maxCustomStringLength = 254

    /// 24xx256 (32 KB). The top 256 bytes are the controller's power-on-hours odometer
    /// (`EEPROM_HOURS_REGION_*` in `src/controller/config.h`); the programmer refuses to burn over them.
    static let eepromSize = 32_768
    static let reservedHoursRegionSize = 256
    static let maxImageSize = eepromSize - reservedHoursRegionSize
}

/// A problem with a configuration, found before anything is written.
nonisolated struct ValidationIssue: Hashable, Sendable, Identifiable {
    enum Severity: Sendable { case error, warning }
    enum Field: Hashable, Sendable {
        case vid, pid, serialNumber, productName, manufacturer
        case customString(UUID)
        case image
    }

    let severity: Severity
    let field: Field
    let message: String

    var id: String { "\(field)-\(message)" }
}

nonisolated enum EEPROMImageError: LocalizedError, Equatable, Sendable {
    case invalidConfig([String])
    case tooShort(Int)
    case badMagic([UInt8])
    case truncated(String)
    case unknownLogLevel(UInt8)

    var errorDescription: String? {
        switch self {
        case .invalidConfig(let messages):
            messages.joined(separator: "\n")
        case .tooShort(let count):
            "This file is only \(count) bytes, which is too short to be a creature configuration."
        case .badMagic(let bytes):
            "This isn't a creature configuration. It should start with \"HOP!\" but starts with \(bytes.hexString)."
        case .truncated(let field):
            "The file ends partway through the \(field)."
        case .unknownLogLevel(let level):
            "The logging level in this file (\(level)) isn't one the firmware knows."
        }
    }
}

/// Encodes and decodes the binary personality image. The format is documented in README.md
/// and in creature-controller `firmware/docs/i2c-eeprom-programmer.md`.
nonisolated enum EEPROMImage {

    // MARK: Validation

    static func validate(_ config: CreatureConfig) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        func error(_ field: ValidationIssue.Field, _ message: String) {
            issues.append(ValidationIssue(severity: .error, field: field, message: message))
        }

        if !isFourDigitHex(config.usbVID) { error(.vid, "The USB VID must be four hex digits.") }
        if !isFourDigitHex(config.usbPID) { error(.pid, "The USB PID must be four hex digits.") }

        checkDescriptorString(config.serialNumber, name: "serial number", field: .serialNumber,
                              max: EEPROMLayout.maxSerialLength, into: &issues)
        checkDescriptorString(config.productName, name: "product name", field: .productName,
                              max: EEPROMLayout.maxProductLength, into: &issues)
        checkDescriptorString(config.manufacturer, name: "manufacturer", field: .manufacturer,
                              max: EEPROMLayout.maxManufacturerLength, into: &issues)

        // Required strings have to end inside the bytes the controller reads at boot.
        let requiredEnd = EEPROMLayout.headerSize
            + 1 + config.serialNumber.utf8.count
            + 1 + config.productName.utf8.count
            + 1 + config.manufacturer.utf8.count
        if requiredEnd > EEPROMLayout.bootReadSize {
            error(.image, "The serial number, product name and manufacturer take \(requiredEnd) bytes, "
                  + "but the controller reads only the first \(EEPROMLayout.bootReadSize) at boot. "
                  + "Shorten them by \(requiredEnd - EEPROMLayout.bootReadSize).")
        }

        var offset = requiredEnd
        for (index, custom) in config.customStrings.enumerated() {
            let length = custom.value.utf8.count
            if custom.value.isEmpty {
                error(.customString(custom.id), "Custom string \(index + 1) is empty. Fill it in or remove it.")
            } else if length > EEPROMLayout.maxCustomStringLength {
                error(.customString(custom.id),
                      "Custom string \(index + 1) is \(length) bytes; the most is \(EEPROMLayout.maxCustomStringLength).")
            }
            offset += 1 + length
            if offset > EEPROMLayout.bootReadSize, requiredEnd <= EEPROMLayout.bootReadSize {
                issues.append(ValidationIssue(
                    severity: .warning, field: .customString(custom.id),
                    message: "Custom string \(index + 1) ends at byte \(offset), past the \(EEPROMLayout.bootReadSize) "
                        + "the controller reads at boot, so the firmware won't see it."))
            }
        }

        if offset > EEPROMLayout.maxImageSize {
            error(.image, "The image is \(offset) bytes; the most that fits below the odometer is \(EEPROMLayout.maxImageSize).")
        }
        return issues
    }

    private static func checkDescriptorString(_ value: String, name: String, field: ValidationIssue.Field,
                                              max: Int, into issues: inout [ValidationIssue]) {
        if value.isEmpty {
            issues.append(.init(severity: .error, field: field, message: "The \(name) can't be empty."))
        } else if !value.allSatisfy({ $0.isASCII && !$0.isNewline }) {
            issues.append(.init(severity: .error, field: field,
                                message: "The \(name) must be plain ASCII; it becomes a USB string descriptor."))
        } else if value.utf8.count > max {
            issues.append(.init(severity: .error, field: field,
                                message: "The \(name) is \(value.utf8.count) characters; the firmware holds \(max)."))
        }
    }

    private static func isFourDigitHex(_ value: String) -> Bool {
        value.count == 4 && value.allSatisfy(\.isHexDigit)
    }

    // MARK: Encoding

    static func encode(_ config: CreatureConfig) throws(EEPROMImageError) -> [UInt8] {
        let errors = validate(config).filter { $0.severity == .error }
        guard errors.isEmpty else { throw .invalidConfig(errors.map(\.message)) }
        return unvalidatedBytes(config)
    }

    /// The bytes for `config` without checking it first. Used to preview an image while it's being edited.
    static func unvalidatedBytes(_ config: CreatureConfig) -> [UInt8] {
        var bytes = EEPROMLayout.magic
        let vid = UInt16(config.usbVID, radix: 16) ?? 0
        let pid = UInt16(config.usbPID, radix: 16) ?? 0
        bytes += [UInt8(vid >> 8), UInt8(vid & 0xFF), UInt8(pid >> 8), UInt8(pid & 0xFF)]
        bytes += [UInt8(clamping: config.versionMajor), UInt8(clamping: config.versionMinor)]
        bytes.append(config.loggingLevel.rawValue)

        func appendString(_ string: String) {
            let utf8 = Array(string.utf8.prefix(255))
            bytes.append(UInt8(utf8.count))
            bytes += utf8
        }
        appendString(config.serialNumber)
        appendString(config.productName)
        appendString(config.manufacturer)
        config.customStrings.forEach { appendString($0.value) }
        return bytes
    }

    // MARK: Decoding

    /// Reads an image back. Accepts a raw dump of the chip too: decoding stops at the first erased
    /// (0xFF) or zero length byte after the required strings.
    static func decode(_ bytes: [UInt8]) throws(EEPROMImageError) -> CreatureConfig {
        guard bytes.count >= EEPROMLayout.headerSize else { throw .tooShort(bytes.count) }
        guard Array(bytes[0..<4]) == EEPROMLayout.magic else { throw .badMagic(Array(bytes[0..<4])) }

        var config = CreatureConfig()
        config.usbVID = String(format: "%02X%02X", bytes[4], bytes[5])
        config.usbPID = String(format: "%02X%02X", bytes[6], bytes[7])
        config.versionMajor = Int(bytes[8])
        config.versionMinor = Int(bytes[9])
        guard let level = LogLevel(rawValue: bytes[10]) else { throw .unknownLogLevel(bytes[10]) }
        config.loggingLevel = level

        var offset = EEPROMLayout.headerSize

        func readRequired(_ field: String) throws(EEPROMImageError) -> String {
            guard offset < bytes.count else { throw .truncated(field) }
            let length = Int(bytes[offset])
            offset += 1
            if length == 0xFF { return "" } // erased, as the firmware treats it
            guard offset + length <= bytes.count else { throw .truncated(field) }
            defer { offset += length }
            return String(decoding: bytes[offset..<offset + length], as: UTF8.self)
        }

        config.serialNumber = try readRequired("serial number")
        config.productName = try readRequired("product name")
        config.manufacturer = try readRequired("manufacturer")

        while offset < bytes.count {
            let length = Int(bytes[offset])
            if length == 0xFF || length == 0 { break }
            offset += 1
            guard offset + length <= bytes.count else { break } // a partial string at the end of a dump
            config.customStrings.append(.init(String(decoding: bytes[offset..<offset + length], as: UTF8.self)))
            offset += length
        }
        return config
    }

    // MARK: Reading a chip

    /// How much of a chip's contents a configuration image covers, given the bytes read so far.
    enum Extent: Equatable {
        /// The image goes on past what's been read: read at least this many bytes in all.
        case needs(Int)
        /// The image is this many bytes long. The byte after it (if read) is the 0xFF or 0x00
        /// that ends the custom strings.
        case complete(Int)
        /// The first bytes aren't a configuration header.
        case notAnImage
    }

    /// Follows the image's length bytes through `prefix` to see whether it holds the whole image.
    static func extent(of prefix: [UInt8]) -> Extent {
        guard prefix.count >= EEPROMLayout.headerSize else { return .needs(EEPROMLayout.headerSize) }
        guard Array(prefix[0..<4]) == EEPROMLayout.magic else { return .notAnImage }

        var offset = EEPROMLayout.headerSize
        var field = 0 // 0-2 are serial, product, manufacturer; then custom strings
        while offset < EEPROMLayout.maxImageSize {
            guard offset < prefix.count else { return .needs(offset + 1) } // need this length byte
            let length = Int(prefix[offset])
            let isRequired = field < 3
            if length == 0xFF {
                if !isRequired { return .complete(offset) } // erased: no more custom strings
                offset += 1                               // an erased required string reads as empty
            } else if length == 0, !isRequired {
                return .complete(offset)
            } else {
                let end = offset + 1 + length
                if end > prefix.count { return .needs(min(end, EEPROMLayout.maxImageSize)) }
                offset = end
            }
            field += 1
        }
        return .complete(EEPROMLayout.maxImageSize)
    }

    // MARK: C source

    /// The image as a C array, for building it into firmware.
    static func cSource(for bytes: [UInt8]) -> String {
        var source = "const char config_array[] = {\n"
        for row in stride(from: 0, to: bytes.count, by: 8) {
            let line = bytes[row..<min(row + 8, bytes.count)].map { String(format: "0x%02X", $0) }
            source += "    " + line.joined(separator: ", ") + ",\n"
        }
        source += "};\n\nint gSizeFullFlashArray = sizeof(config_array);\n"
        return source
    }
}

nonisolated extension Collection<UInt8> {
    var hexString: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}
