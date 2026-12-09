import Foundation
import Testing
@testable import Creature_Configurator

@MainActor
@Suite("Config editor")
struct ConfigEditorTests {

    private func temporaryFile(_ bytes: [UInt8], name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CreatureConfiguratorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func opensABinFile() throws {
        let url = try temporaryFile(EEPROMCompatibilityTests.burnedBeaky, name: "Beaky.bin")
        let editor = ConfigEditor()
        editor.open(url)

        #expect(editor.config.productName == "Beaky")
        #expect(editor.fileURL == url)
        #expect(editor.source == "Beaky.bin")
        #expect(editor.alert == nil)
        #expect(!editor.hasErrors)
    }

    @Test func keepsTheFormWhenAFileWontOpen() throws {
        let url = try temporaryFile(Array("not a config".utf8), name: "junk.bin")
        let editor = ConfigEditor()
        editor.config.productName = "Mine"
        editor.open(url)

        #expect(editor.config.productName == "Mine")
        #expect(editor.fileURL == nil)
        #expect(editor.alert?.title == "Couldn't open junk.bin")
    }

    @Test func takesAConfigurationReadFromAChip() throws {
        let url = try temporaryFile(EEPROMCompatibilityTests.burnedBeaky, name: "Beaky.bin")
        let editor = ConfigEditor()
        editor.open(url)

        var chip = editor.config
        chip.productName = "Mango"
        editor.loadFromChip(chip)

        #expect(editor.config.productName == "Mango")
        #expect(editor.fileURL == nil) // ⌘S mustn't overwrite Beaky.bin with Mango
        #expect(editor.source == "Read from chip")
    }

    @Test func exportsTheImageNamedForTheCreature() throws {
        let editor = ConfigEditor()
        editor.config = try EEPROMImage.decode(EEPROMCompatibilityTests.burnedBeaky)
        editor.requestExport(.binary)

        #expect(editor.isExporting)
        #expect(editor.exportFilename == "Beaky.bin")
        #expect(editor.exportDocument.data == Data(EEPROMCompatibilityTests.burnedBeaky))

        editor.requestExport(.cSource)
        #expect(editor.exportFilename == "Beaky_config.c")
        #expect(String(decoding: editor.exportDocument.data, as: UTF8.self).contains("0x48, 0x4F, 0x50, 0x21"))
    }

    @Test func wontExportAConfigurationWithErrors() {
        let editor = ConfigEditor() // a new configuration is missing its PID and strings
        #expect(editor.hasErrors)
        editor.requestExport(.binary)

        #expect(!editor.isExporting)
        #expect(editor.alert != nil)
    }

    @Test func cancellingASaveIsntAnError() {
        let editor = ConfigEditor()
        editor.exportFinished(.failure(CocoaError(.userCancelled)))
        #expect(editor.alert == nil)
    }

    @Test func savingABinaryBecomesTheOpenFile() throws {
        let editor = ConfigEditor()
        editor.config = try EEPROMImage.decode(EEPROMCompatibilityTests.burnedBeaky)
        editor.requestExport(.binary)
        let url = URL(filePath: "/tmp/Beaky.bin")
        editor.exportFinished(.success(url))
        #expect(editor.fileURL == url)
        #expect(editor.source == "Beaky.bin")

        editor.requestExport(.cSource)
        editor.exportFinished(.success(URL(filePath: "/tmp/Beaky_config.c")))
        #expect(editor.fileURL == url) // a C export isn't something we can reopen
    }
}

@MainActor
@Suite("Programmer model")
struct ProgrammerModelTests {

    @Test func readingNeedsAProgrammer() {
        let model = ProgrammerModel() // hasn't scanned yet, so no device is attached
        var applied = false
        model.readChip { _ in applied = true }

        #expect(model.phase == .failed(.noProgrammerSelected, during: nil))
        #expect(!applied)
        #expect(!model.isRunning)
    }

    @Test func explainsABlankChip() {
        #expect(throws: ProgrammerError.invalidImage("The chip is blank.")) {
            try ProgrammerModel.decodeChip([UInt8](repeating: 0xFF, count: 11))
        }
    }

    @Test func explainsAChipThatIsntACreatureConfig() {
        #expect {
            try ProgrammerModel.decodeChip(Array("NOPE, not ours".utf8))
        } throws: { error in
            guard case .invalidImage(let message) = error as? ProgrammerError else { return false }
            return message.contains("HOP!")
        }
    }

    @Test func decodesAChip() throws {
        #expect(try ProgrammerModel.decodeChip(EEPROMCompatibilityTests.burnedBeaky).serialNumber == "CC0001")
    }
}
