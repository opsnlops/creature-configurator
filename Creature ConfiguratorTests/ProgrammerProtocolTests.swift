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

@Suite("Reading a chip")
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
        // Header only, then the serial number's length byte is needed.
        ([UInt8](EEPROMCompatibilityTests.burnedBeaky.prefix(11)), 12),
        // The serial number's length (6) is known: read to the end of it.
        ([UInt8](EEPROMCompatibilityTests.burnedBeaky.prefix(12)), 18),
        // The whole image is known; the next byte is a custom string length that must be read.
        (EEPROMCompatibilityTests.burnedBeaky, 51),
        // An erased length byte after the required strings ends the image.
        (EEPROMCompatibilityTests.burnedBeaky + [0xFF], nil),
    ] as [([UInt8], Int?)])
    func knowsHowMuchMoreToRead(prefix: [UInt8], expected: Int?) {
        #expect(EEPROMImage.nextReadLength(after: prefix) == expected)
    }
}

/// Collects log lines from a `@Sendable` callback.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ line: String) { lock.withLock { storage.append(line) } }
    var lines: [String] { lock.withLock { storage } }
}
