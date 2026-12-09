import Foundation
import Testing
@testable import Creature_Configurator

private func beaky() -> CreatureConfig {
    var config = CreatureConfig()
    config.usbVID = "2E8A"
    config.usbPID = "0001"
    config.versionMajor = 1
    config.versionMinor = 2
    config.loggingLevel = .debug
    config.serialNumber = "CC0001"
    config.productName = "Beaky"
    config.manufacturer = "April's Creature Workshop"
    return config
}

private func client(for simulator: FirmwareSimulator) -> ProgrammerClient {
    var client = ProgrammerClient(transport: simulator)
    client.settleTime = .zero
    client.replyTimeout = .milliseconds(50)
    client.sleep = { _ in }
    return client
}

@Suite("EEPROM image")
struct EEPROMImageTests {

    @Test func encodesTheDocumentedLayout() throws {
        let bytes = try EEPROMImage.encode(beaky())
        #expect(Array(bytes[0..<11]) == [0x48, 0x4F, 0x50, 0x21, 0x2E, 0x8A, 0x00, 0x01, 0x01, 0x02, 0x04])
        #expect(bytes[11] == 6)
        #expect(String(decoding: bytes[12..<18], as: UTF8.self) == "CC0001")
        #expect(bytes[18] == 5)
        #expect(bytes.count == 11 + 7 + 6 + 26)
    }

    @Test func roundTrips() throws {
        var config = beaky()
        config.customStrings = [.init("left wing"), .init("🦜")]
        let decoded = try EEPROMImage.decode(EEPROMImage.encode(config))
        #expect(decoded.serialNumber == config.serialNumber)
        #expect(decoded.productName == config.productName)
        #expect(decoded.manufacturer == config.manufacturer)
        #expect(decoded.loggingLevel == .debug)
        #expect(decoded.versionMajor == 1 && decoded.versionMinor == 2)
        #expect(decoded.customStrings.map(\.value) == ["left wing", "🦜"])
    }

    @Test func decodesAChipDumpWithErasedTail() throws {
        let bytes = try EEPROMImage.encode(beaky()) + [UInt8](repeating: 0xFF, count: 200)
        let decoded = try EEPROMImage.decode(bytes)
        #expect(decoded.productName == "Beaky")
        #expect(decoded.customStrings.isEmpty)
    }

    @Test func rejectsGarbage() {
        #expect(throws: EEPROMImageError.tooShort(3)) { try EEPROMImage.decode([1, 2, 3]) }
        #expect(throws: EEPROMImageError.self) { try EEPROMImage.decode(Array("NOPE and more bytes".utf8)) }
        var truncated = try! EEPROMImage.encode(beaky())
        truncated.removeLast(5)
        #expect(throws: EEPROMImageError.truncated("manufacturer")) { try EEPROMImage.decode(truncated) }
    }

    @Test func requiredStringsMustFitTheBootRead() {
        var config = beaky()
        config.serialNumber = "SERIAL-NUMBER-1"   // 15
        config.productName = "Mister Parrot 9"    // 15
        // 11 + 16 + 16 + 26 = 69 > 60
        let errors = EEPROMImage.validate(config).filter { $0.severity == .error }
        #expect(errors.contains { $0.field == .image })
        #expect(throws: EEPROMImageError.self) { try EEPROMImage.encode(config) }
    }

    @Test func customStringsPastTheBootReadAreWarnings() throws {
        var config = beaky()
        config.customStrings = [.init("this string runs past byte sixty")]
        let issues = EEPROMImage.validate(config)
        #expect(issues.count == 1)
        #expect(issues.first?.severity == .warning)
        _ = try EEPROMImage.encode(config) // warnings don't block
    }

    @Test func descriptorStringsAreLimited() {
        var config = beaky()
        config.serialNumber = "0123456789ABCDEF" // 16 > 15
        config.productName = "Café"
        config.usbPID = "12G4"
        let fields = Set(EEPROMImage.validate(config).filter { $0.severity == .error }.map(\.field))
        #expect(fields.isSuperset(of: [.serialNumber, .productName, .pid]))
    }

    @Test func emptyCustomStringsAreErrors() {
        var config = beaky()
        let custom = CreatureConfig.CustomString("")
        config.customStrings = [custom]
        #expect(EEPROMImage.validate(config).contains { $0.field == .customString(custom.id) && $0.severity == .error })
    }

    @Test func cSourceListsEveryByte() throws {
        let bytes = try EEPROMImage.encode(beaky())
        let source = EEPROMImage.cSource(for: bytes)
        #expect(source.hasPrefix("const char config_array[] = {\n    0x48, 0x4F, 0x50, 0x21,"))
        #expect(source.components(separatedBy: "0x").count - 1 == bytes.count)
        #expect(source.hasSuffix("int gSizeFullFlashArray = sizeof(config_array);\n"))
    }
}

@Suite("Programmer protocol")
struct ProgrammerClientTests {

    @Test func programsAndVerifiesTheImage() throws {
        let simulator = FirmwareSimulator()
        let client = client(for: simulator)
        let image = try EEPROMImage.encode(beaky())

        let info = try client.connect()
        #expect(info.version == "9.9.9")

        var steps: [ProgrammingStep] = []
        try client.program(image) { steps.append($0) }

        #expect(steps == [.loading, .burning, .verifying])
        #expect(Array(simulator.eeprom[0..<image.count]) == image)
        #expect(simulator.eeprom[image.count] == 0xFF) // nothing past the image
        #expect(simulator.sentCommands == ["I", "L\(image.count)", "B", "V"])
    }

    /// The bug that kept in-app programming from working: ESC before `B` wipes the loaded image,
    /// so the chip gets zeros and `V` happily "verifies" them.
    @Test func neverSendsEscapeBetweenLoadAndVerify() throws {
        let simulator = FirmwareSimulator()
        let client = client(for: simulator)
        try client.connect()
        try client.program(try EEPROMImage.encode(beaky()))

        let writes = simulator.rawWrites
        let loadIndex = try #require(writes.firstIndex { $0.first == UInt8(ascii: "L") })
        #expect(!writes[(loadIndex + 1)...].contains { $0.contains(0x1B) })
    }

    @Test func commandsEndWithLineFeedOnly() throws {
        let simulator = FirmwareSimulator()
        let client = client(for: simulator)
        try client.connect()
        try client.program(try EEPROMImage.encode(beaky()))
        let commandWrites = simulator.rawWrites.filter { $0.last == 0x0A }
        #expect(!commandWrites.isEmpty)
        #expect(!simulator.rawWrites.contains { $0.contains(0x0D) })
    }

    @Test func recoversFromAnAbandonedLoad() throws {
        let simulator = FirmwareSimulator()
        // A previous session sent L1000 and walked away after 10 bytes.
        try simulator.write(Array("L1000\n".utf8) + [UInt8](repeating: 0x42, count: 10))
        simulator.discardInput()
        #expect(simulator.state == .filling)

        let client = client(for: simulator)
        let info = try client.connect()
        #expect(info.version == "9.9.9")
        #expect(simulator.state == .idle)

        let image = try EEPROMImage.encode(beaky())
        try client.program(image)
        #expect(Array(simulator.eeprom[0..<image.count]) == image)
    }

    @Test func reportsADeadProgrammer() {
        let simulator = FirmwareSimulator()
        simulator.isDead = true
        #expect(throws: ProgrammerError.notResponding) { try client(for: simulator).connect() }
    }

    @Test func reportsAVerifyMismatch() throws {
        let simulator = FirmwareSimulator()
        simulator.stuckAddress = 7
        let client = client(for: simulator)
        try client.connect()
        #expect(throws: ProgrammerError.verifyFailed("Mismatch at byte 7: expected 0x01, got 0xFF")) {
            try client.program(try EEPROMImage.encode(beaky()))
        }
    }

    @Test func rejectsOversizedImagesBeforeSendingThem() {
        let simulator = FirmwareSimulator()
        let image = [UInt8](repeating: 0, count: EEPROMLayout.maxImageSize + 1)
        #expect(throws: ProgrammerError.self) { try client(for: simulator).program(image) }
        #expect(simulator.rawWrites.isEmpty)
    }
}
