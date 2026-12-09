import AppKit
import SwiftUI

@main
struct CreatureConfiguratorApp: App {

    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var editor = ConfigEditor()
    @State private var programmer = ProgrammerModel()

    var body: some Scene {
        Window("Creature Configurator", id: "main") {
            ContentView(editor: editor, programmer: programmer)
        }
        .defaultSize(width: 1000, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(editor: editor, programmer: programmer)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AppCommands: Commands {
    let editor: ConfigEditor
    let programmer: ProgrammerModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Configuration") { editor.newConfiguration() }
                .keyboardShortcut("n")
            Button("Open…") { editor.isImporting = true }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Export Binary…") { editor.requestExport(.binary) }
                .keyboardShortcut("s")
                .disabled(editor.hasErrors)
            Button("Export C Array…") { editor.requestExport(.cSource) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(editor.hasErrors)
        }
        CommandMenu("Programmer") {
            Button("Program EEPROM") { programmer.program(editor.config) }
                .keyboardShortcut("b")
                .disabled(editor.hasErrors || programmer.selectedDevice == nil || programmer.isBusy)
            Button("Read from Chip") { programmer.readChip(then: editor.loadFromChip) }
                .keyboardShortcut("r")
                .disabled(programmer.selectedDevice == nil || programmer.isBusy)
            Button("Cancel") { programmer.cancel() }
                .keyboardShortcut(".")
                .disabled(!programmer.isRunning)
            Divider()
            Button("Identify Programmer") { Task { await programmer.identify() } }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(programmer.selectedDevice == nil || programmer.isBusy)
            Button("Clear Log") { programmer.clearLog() }
        }
    }
}
