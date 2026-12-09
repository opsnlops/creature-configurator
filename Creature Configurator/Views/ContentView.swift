import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    @Bindable var editor: ConfigEditor
    var programmer: ProgrammerModel

    @State private var showsProgrammer = true

    var body: some View {
        ConfigForm(editor: editor)
            .navigationTitle(editor.config.productName.isEmpty ? "Creature Configurator" : editor.config.productName)
            .navigationSubtitle(editor.fileURL?.lastPathComponent ?? "Not saved")
            .inspector(isPresented: $showsProgrammer) {
                ProgrammerPanel(programmer: programmer, editor: editor)
                    .inspectorColumnWidth(min: 300, ideal: 340, max: 440)
            }
            .toolbar { toolbar }
            .fileImporter(isPresented: $editor.isImporting, allowedContentTypes: [.data],
                          onCompletion: editor.importFinished)
            .fileExporter(isPresented: $editor.isExporting, document: editor.exportDocument,
                          contentType: editor.exportContentType, defaultFilename: editor.exportFilename,
                          onCompletion: editor.exportFinished)
            .alert(editor.alert?.title ?? "", isPresented: alertBinding, presenting: editor.alert) { _ in
                Button("OK") {}
            } message: { alert in
                Text(alert.message)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                editor.open(url)
                return true
            }
            .task { await programmer.monitorDevices() }
            .frame(minWidth: 820, minHeight: 600)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("Open", systemImage: "folder") { editor.isImporting = true }
                .help("Open a configuration (.bin)")

            Menu("Export", systemImage: "square.and.arrow.up") {
                Button("Binary (.bin)…", systemImage: "doc") { editor.requestExport(.binary) }
                Button("C Array (.c)…", systemImage: "chevron.left.forwardslash.chevron.right") {
                    editor.requestExport(.cSource)
                }
            }
            .disabled(editor.hasErrors)
            .help("Save the image for Serial.app or firmware")
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button("Programmer", systemImage: "sidebar.trailing") { showsProgrammer.toggle() }
                .help(showsProgrammer ? "Hide the programmer" : "Show the programmer")
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { editor.alert != nil }, set: { if !$0 { editor.alert = nil } })
    }
}

#Preview {
    ContentView(editor: ConfigEditor(), programmer: ProgrammerModel())
        .frame(width: 1000, height: 760)
}
