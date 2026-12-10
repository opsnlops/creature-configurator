import Foundation
import Testing
@testable import Creature_Configurator

private func makeClient(_ simulator: FirmwareSimulator) -> ProgrammerClient {
    var client = ProgrammerClient(transport: simulator)
    client.settleTime = .zero
    client.replyTimeout = .milliseconds(50)
    client.sleep = { _ in }
    return client
}

private func sampleConfig(custom: [String] = []) -> CreatureConfig {
    var config = CreatureConfig()
    config.usbPID = "0001"
    config.serialNumber = "CC0001"
    config.productName = "Beaky"
    config.customStrings = custom.map { .init($0) }
    return config
}

@Suite("Programmer protocol edge cases")
struct ProgrammerEdgeCaseTests {

    @Test func skipsBannersAndStrayLines() throws {
        let simulator = FirmwareSimulator()
        simulator.chatter = ["I2C EEPROM Programmer 3.4.0 ready. H for help.", "debug: something"]
        let received = LineCollector()
        var client = makeClient(simulator)
        client.log = { entry in
            if entry.kind == .received { received.append(entry.text) }
        }

        let image = try EEPROMImage.encode(sampleConfig())
        try client.connect()
        try client.program(image)

        #expect(Array(simulator.eeprom[0..<image.count]) == image)
        #expect(received.lines.contains("I2C EEPROM Programmer 3.4.0 ready. H for help.")) // logged, not fatal
    }

    @Test func reportsALoadTheProgrammerRefuses() throws {
        let simulator = FirmwareSimulator()
        simulator.loadRejection = "Size too large: 99999 (max is 32768)"
        let client = makeClient(simulator)
        try client.connect()
        let image = try EEPROMImage.encode(sampleConfig())
        #expect(throws: ProgrammerError.rejected(command: "L\(image.count)", message: "Size too large: 99999 (max is 32768)")) {
            try client.program(image)
        }
        #expect(!simulator.sentCommands.contains("B"))
    }

    @Test func timesOutWhenTheBurnNeverAnswers() throws {
        let simulator = FirmwareSimulator()
        simulator.ignoredCommands = ["B"]
        let client = makeClient(simulator)
        try client.connect()
        #expect(throws: ProgrammerError.timeout(waitingFor: "a reply to B")) {
            try client.program(try EEPROMImage.encode(sampleConfig()))
        }
        #expect(!simulator.sentCommands.contains("V"))
    }

    @Test func recoversFromALargeAbandonedLoad() throws {
        let simulator = FirmwareSimulator()
        try simulator.write(Array("L20000\n".utf8)) // needs ~39 chunks of filler
        simulator.discardInput()

        let client = makeClient(simulator)
        #expect(try client.connect().version == "9.9.9")
        #expect(simulator.state == .idle)
    }

    @Test func stopsBeforeTouchingTheChipWhenCancelled() async throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let task = Task { () -> (Result<Void, ProgrammerError>, [String]) in
            while !Task.isCancelled { await Task.yield() }
            let simulator = FirmwareSimulator()
            let result = Result { () throws(ProgrammerError) in try makeClient(simulator).program(image) }
            return (result, simulator.sentCommands)
        }
        task.cancel()
        let (result, commands) = await task.value

        guard case .failure(.cancelled) = result else {
            Issue.record("Expected .cancelled, got \(result)")
            return
        }
        #expect(commands.isEmpty)
    }

    @Test func rejectsAnEmptyImage() {
        let simulator = FirmwareSimulator()
        #expect(throws: ProgrammerError.invalidImage("The image is empty.")) { try makeClient(simulator).program([]) }
        #expect(simulator.rawWrites.isEmpty)
    }
}

@Suite("Reading a chip with V (firmware without D)")
struct ReadChipTests {

    /// Puts `bytes` on the simulated chip, as if a previous session had burned them.
    private func chip(holding bytes: [UInt8]) -> FirmwareSimulator {
        let simulator = FirmwareSimulator()
        simulator.eeprom.replaceSubrange(0..<bytes.count, with: bytes)
        return simulator
    }

    @Test func readsBackWhatWasBurned() throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let simulator = chip(holding: image)
        let client = makeClient(simulator)
        try client.connect()

        #expect(try client.readImage() == image)
        #expect(try EEPROMImage.decode(client.readImage()).productName == "Beaky")
    }

    @Test func neverWritesToTheChip() throws {
        let image = try EEPROMImage.encode(sampleConfig(custom: ["wing"]))
        let simulator = chip(holding: image)
        let before = simulator.eeprom
        let client = makeClient(simulator)
        try client.connect()
        _ = try client.readImage()

        #expect(!simulator.sentCommands.contains("B"))
        #expect(simulator.eeprom == before)
    }

    @Test func followsCustomStringsPastTheBootRead() throws {
        let config = sampleConfig(custom: ["left wing servo", "right wing servo", "tail"])
        let image = try EEPROMImage.encode(config)
        #expect(image.count > EEPROMLayout.bootReadSize)
        let client = makeClient(chip(holding: image))
        try client.connect()

        let read = try client.readImage()
        #expect(read == image)
        #expect(try EEPROMImage.decode(read).customStrings.map(\.value) == ["left wing servo", "right wing servo", "tail"])
    }

    @Test func aBlankChipReadsAsJustTheHeader() throws {
        let client = makeClient(FirmwareSimulator())
        try client.connect()
        let read = try client.readImage()
        #expect(read == [UInt8](repeating: 0xFF, count: EEPROMLayout.headerSize))
        #expect(throws: ProgrammerError.invalidImage("The chip is blank.")) {
            try ProgrammerModel.decodeChip(read)
        }
    }

    @Test func stopsAfterTheHeaderOnSomethingElse() throws {
        let junk: [UInt8] = Array("NOPE, not ours at all".utf8)
        let simulator = chip(holding: junk)
        let client = makeClient(simulator)
        try client.connect()
        let read = try client.readImage()
        #expect(read == Array(junk.prefix(EEPROMLayout.headerSize)))
        #expect(throws: ProgrammerError.self) { try ProgrammerModel.decodeChip(read) }
    }

    @Test func reportsProgressThatOnlyMovesForward() throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let client = makeClient(chip(holding: image))
        try client.connect()
        var updates: [(Int, Int)] = []
        _ = try client.readImage { updates.append(($0, $1)) }

        #expect(updates.first?.0 == 0)
        #expect(updates.last.map { $0.0 == image.count && $0.1 == image.count } == true)
        #expect(zip(updates, updates.dropFirst()).allSatisfy { $0.0 <= $1.0 })
    }

    @Test func parsesTheFirmwaresMismatchMessage() {
        let parsed = ProgrammerClient.parseMismatch("Mismatch at byte 17: expected 0xFF, got 0x4b")
        #expect(parsed?.index == 17)
        #expect(parsed?.actual == 0x4B)
        #expect(ProgrammerClient.parseMismatch("No data to verify!") == nil)
    }

    @Test(arguments: [
        // Not even a header yet.
        ([UInt8](), .needs(11)),
        // Header only, then the serial number's length byte is needed.
        ([UInt8](EEPROMCompatibilityTests.burnedBeaky.prefix(11)), .needs(12)),
        // The serial number's length (6) is known: read to the end of it.
        ([UInt8](EEPROMCompatibilityTests.burnedBeaky.prefix(12)), .needs(18)),
        // The whole image is known; the next byte is a custom string length that must be read.
        (EEPROMCompatibilityTests.burnedBeaky, .needs(51)),
        // An erased length byte after the required strings ends the image.
        (EEPROMCompatibilityTests.burnedBeaky + [0xFF], .complete(50)),
        // So does a zero, and anything read past the end doesn't matter.
        (EEPROMCompatibilityTests.burnedBeaky + [0x00, 0x12, 0x34], .complete(50)),
        // Not a configuration.
        (Array("NOPE, not ours".utf8), .notAnImage),
    ] as [([UInt8], EEPROMImage.Extent)])
    func knowsHowMuchMoreToRead(prefix: [UInt8], expected: EEPROMImage.Extent) {
        #expect(EEPROMImage.extent(of: prefix) == expected)
    }
}

/// Collects log lines from a `@Sendable` callback.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ line: String) { lock.withLock { storage.append(line) } }
    var lines: [String] { lock.withLock { storage } }
}

@Suite("Reading a chip with D")
struct DumpReadTests {

    private func chip(holding bytes: [UInt8]) -> FirmwareSimulator {
        let simulator = FirmwareSimulator()
        simulator.supportsDump = true
        simulator.eeprom.replaceSubrange(0..<bytes.count, with: bytes)
        return simulator
    }

    private func connectedClient(_ simulator: FirmwareSimulator) throws -> ProgrammerClient {
        let client = makeClient(simulator)
        try client.connect()
        return client
    }

    @Test func readsATypicalConfigInOneDump() throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let simulator = chip(holding: image)
        let client = try connectedClient(simulator)

        #expect(try client.readImage() == image)
        #expect(simulator.sentCommands.filter { $0.hasPrefix("D") } == ["D0,256"])
        #expect(!simulator.sentCommands.contains { $0.hasPrefix("L") || $0 == "V" || $0 == "B" })
    }

    @Test func dumpsMoreWhenCustomStringsRunPastTheFirstRange() throws {
        let custom = [String(repeating: "a", count: 254), String(repeating: "b", count: 254), "tail"]
        let image = try EEPROMImage.encode(sampleConfig(custom: custom))
        #expect(image.count > 2 * ProgrammerClient.dumpChunkSize)
        let simulator = chip(holding: image)
        let client = try connectedClient(simulator)

        let read = try client.readImage()
        #expect(read == image)
        #expect(try EEPROMImage.decode(read).customStrings.map(\.value) == custom)
        // Each dump starts where the last one stopped.
        let dumps = simulator.sentCommands.filter { $0.hasPrefix("D") }
        #expect(dumps.first == "D0,256")
        #expect(dumps.count >= 3)
    }

    @Test func readsAFullChipWithoutRunningIntoTheOdometer() throws {
        // Custom strings all the way to the 32,512-byte limit.
        var config = sampleConfig()
        let header = EEPROMImage.unvalidatedBytes(config).count
        let strings = (EEPROMLayout.maxImageSize - header) / 255
        config.customStrings = (0..<strings).map { _ in .init(String(repeating: "x", count: 254)) }
        let image = EEPROMImage.unvalidatedBytes(config)
        #expect(image.count <= EEPROMLayout.maxImageSize)
        let simulator = chip(holding: image)
        simulator.eeprom.replaceSubrange(EEPROMLayout.maxImageSize..<32_768, with: [UInt8](repeating: 0x42, count: 256))

        let read = try connectedClient(simulator).readImage()
        #expect(read == image)
        #expect(simulator.sentCommands.allSatisfy { command in
            guard command.hasPrefix("D"), let comma = command.firstIndex(of: ",") else { return true }
            let start = Int(command.dropFirst().prefix(upTo: comma))!
            let length = Int(command[command.index(after: comma)...])!
            return start + length <= EEPROMLayout.maxImageSize
        })
    }

    @Test func aBlankChipIsBlank() throws {
        let read = try connectedClient(chip(holding: [])).readImage()
        #expect(read == [UInt8](repeating: 0xFF, count: EEPROMLayout.headerSize))
        #expect(throws: ProgrammerError.invalidImage("The chip is blank.")) { try ProgrammerModel.decodeChip(read) }
    }

    @Test func somethingElseStopsAfterTheHeader() throws {
        let junk = Array("NOPE, not ours at all".utf8)
        let read = try connectedClient(chip(holding: junk)).readImage()
        #expect(read == Array(junk.prefix(EEPROMLayout.headerSize)))
    }

    @Test func reportsAMissingChip() throws {
        let simulator = chip(holding: [])
        simulator.chipMissing = true
        let client = try connectedClient(simulator)

        let expected = ProgrammerError.rejected(command: "D0,256", message: "I2C read failed at 0x0000 (no ACK from 0x50?)")
        #expect(throws: expected) { try client.readImage() }
        #expect(expected.recoverySuggestion?.contains("seated") == true)
        #expect(!simulator.sentCommands.contains("V")) // a real error, not a reason to fall back
    }

    @Test func skipsStrayLinesInTheMiddleOfADump() throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let simulator = chip(holding: image)
        simulator.chatter = ["debug: something"]
        #expect(try connectedClient(simulator).readImage() == image)
    }

    @Test func fallsBackToVerifyOnOlderFirmware() throws {
        let image = try EEPROMImage.encode(sampleConfig())
        let simulator = chip(holding: image)
        simulator.supportsDump = false
        let notes = LineCollector()
        var client = makeClient(simulator)
        client.log = { if $0.kind == .note { notes.append($0.text) } }
        try client.connect()

        #expect(try client.readImage() == image)
        #expect(simulator.sentCommands.filter { $0.hasPrefix("D") } == ["D0,256"]) // asked once
        #expect(simulator.sentCommands.contains("V"))
        #expect(notes.lines.contains { $0.contains("no D command") })
    }

    @Test func parsesDumpLines() {
        #expect(ProgrammerClient.parseDumpLine("DUMP 0x0000 32768") == .header(start: 0, length: 32_768))
        #expect(ProgrammerClient.parseDumpLine("DUMP 0x0100 256") == .header(start: 256, length: 256))
        #expect(ProgrammerClient.parseDumpLine("0x0020: 48 4F 50 21 2e 8a") == .data(address: 32, bytes: [0x48, 0x4F, 0x50, 0x21, 0x2E, 0x8A]))
        #expect(ProgrammerClient.parseDumpLine("OK Dumped 64 bytes") == .other)
        #expect(ProgrammerClient.parseDumpLine("0x0020:") == .other)
        #expect(ProgrammerClient.parseDumpLine("0x0020: 4") == .other)
    }
}

@Suite("Programmer firmware fixes")
struct FirmwareFixTests {

    @Test func programsWithTheESCFix() throws {
        // With creature-controller#56, ESC also forgets the image's size. The client only sends ESC
        // before L, so programming works the same.
        let simulator = FirmwareSimulator()
        simulator.escClearsImage = true
        let client = makeClient(simulator)
        try client.connect()
        let image = try EEPROMImage.encode(sampleConfig())
        try client.program(image)
        #expect(Array(simulator.eeprom[0..<image.count]) == image)
    }

    @Test func reportsABurnTheChipDidntTake() throws {
        let simulator = FirmwareSimulator()
        simulator.chipMissing = true
        let client = makeClient(simulator)
        try client.connect()

        let expected = ProgrammerError.rejected(command: "B", message: "I2C write failed at 0x0000 (no ACK from 0x50?)")
        #expect(throws: expected) { try client.program(try EEPROMImage.encode(sampleConfig())) }
        #expect(!simulator.sentCommands.contains("V"))
        #expect(expected.recoverySuggestion != nil)
    }
}
