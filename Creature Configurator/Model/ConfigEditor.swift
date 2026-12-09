import Foundation
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

/// The configuration being edited, plus opening and exporting it.
@Observable
final class ConfigEditor {

    enum ExportKind {
        case binary, cSource
    }

    struct Alert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var config = CreatureConfig()
    private(set) var fileURL: URL?
    /// Where the configuration came from, for the window's subtitle.
    private(set) var source = "Not saved"

    var isImporting = false
    var isExporting = false
    private(set) var exportDocument = ExportDocument(data: Data())
    private(set) var exportContentType: UTType = .eepromImage
    private(set) var exportFilename = "config.bin"

    var alert: Alert?

    private let logger = Logger(subsystem: "creature.engineering.CreatureConfigurator", category: "ConfigEditor")

    var issues: [ValidationIssue] { EEPROMImage.validate(config) }
    var hasErrors: Bool { issues.contains { $0.severity == .error } }
    var imageBytes: [UInt8] { EEPROMImage.unvalidatedBytes(config) }

    func newConfiguration() {
        config = CreatureConfig()
        fileURL = nil
        source = "Not saved"
    }

    /// Replaces the form with a configuration read off a chip.
    func loadFromChip(_ chipConfig: CreatureConfig) {
        config = chipConfig
        fileURL = nil
        source = "Read from chip"
    }

    // MARK: Opening

    func open(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let bytes = try [UInt8](Data(contentsOf: url))
            config = try EEPROMImage.decode(bytes)
            fileURL = url
            source = url.lastPathComponent
            logger.info("Opened \(url.lastPathComponent, privacy: .public) (\(bytes.count) bytes)")
        } catch {
            logger.error("Couldn't open \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            alert = Alert(title: "Couldn't open \(url.lastPathComponent)", message: error.localizedDescription)
        }
    }

    func importFinished(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            open(url)
        case .failure(let error):
            alert = Alert(title: "Couldn't open the file", message: error.localizedDescription)
        }
    }

    // MARK: Exporting

    func requestExport(_ kind: ExportKind) {
        do {
            let bytes = try EEPROMImage.encode(config)
            let baseName = config.productName.isEmpty ? "config" : config.productName
            switch kind {
            case .binary:
                exportDocument = ExportDocument(data: Data(bytes))
                exportContentType = .eepromImage
                exportFilename = "\(baseName).bin"
            case .cSource:
                exportDocument = ExportDocument(data: Data(EEPROMImage.cSource(for: bytes).utf8))
                exportContentType = .cSource
                exportFilename = "\(baseName)_config.c"
            }
            isExporting = true
        } catch {
            alert = Alert(title: "This configuration can't be exported yet", message: error.localizedDescription)
        }
    }

    func exportFinished(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            logger.info("Exported \(url.path, privacy: .public)")
            if exportContentType == .eepromImage {
                fileURL = url
                source = url.lastPathComponent
            }
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            alert = Alert(title: "Couldn't save the file", message: error.localizedDescription)
        }
    }
}

/// Raw bytes handed to `fileExporter`.
nonisolated struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.eepromImage, .cSource]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

nonisolated extension UTType {
    /// `.bin` files. There's no system type for the extension, so this is a dynamic type conforming to data.
    static let eepromImage = UTType(filenameExtension: "bin", conformingTo: .data) ?? .data
}
