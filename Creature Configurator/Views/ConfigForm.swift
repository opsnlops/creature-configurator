import SwiftUI

struct ConfigForm: View {

    @Bindable var editor: ConfigEditor

    var body: some View {
        let issues = editor.issues

        Form {
            Section {
                HexField("Vendor ID", text: $editor.config.usbVID, prompt: "2E8A")
                HexField("Product ID", text: $editor.config.usbPID, prompt: "0001")
                LabeledContent("Version") {
                    HStack(spacing: 16) {
                        Stepper("\(editor.config.versionMajor)", value: $editor.config.versionMajor, in: 0...99)
                            .monospacedDigit()
                        Text(".").foregroundStyle(.secondary)
                        Stepper("\(editor.config.versionMinor)", value: $editor.config.versionMinor, in: 0...99)
                            .monospacedDigit()
                    }
                }
            } header: {
                Text("USB Identity")
            } footer: {
                IssueList(issues: issues.filter { [.vid, .pid].contains($0.field) })
            }

            Section {
                LimitedTextField("Serial Number", text: $editor.config.serialNumber, prompt: "CC0001",
                                 limit: EEPROMLayout.maxSerialLength)
                LimitedTextField("Product Name", text: $editor.config.productName, prompt: "Beaky",
                                 limit: EEPROMLayout.maxProductLength)
                LimitedTextField("Manufacturer", text: $editor.config.manufacturer,
                                 prompt: "April's Creature Workshop", limit: EEPROMLayout.maxManufacturerLength)
                Picker("Logging Level", selection: $editor.config.loggingLevel) {
                    ForEach(LogLevel.allCases.reversed()) { level in
                        Text(level.name).tag(level)
                    }
                }
            } header: {
                Text("Personality")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    IssueList(issues: issues.filter {
                        [.serialNumber, .productName, .manufacturer].contains($0.field)
                    })
                    Text("The product name becomes the USB product string, which udev uses to start "
                         + "creature-controller@NAME on the creature's computer.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach($editor.config.customStrings) { $custom in
                    let index = (editor.config.customStrings.firstIndex { $0.id == custom.id } ?? 0) + 1
                    LabeledContent("String \(index)") {
                        HStack {
                            TextField("String \(index)", text: $custom.value, prompt: Text("Value"))
                                .labelsHidden()
                            Button("Remove", systemImage: "minus.circle.fill", role: .destructive) {
                                withAnimation { editor.config.customStrings.removeAll { $0.id == custom.id } }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
                Button("Add Custom String", systemImage: "plus") {
                    withAnimation { editor.config.customStrings.append(.init()) }
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Custom Strings")
            } footer: {
                IssueList(issues: issues.filter {
                    if case .customString = $0.field { true } else { false }
                })
            }

            Section("Image") {
                ImageSummary(bytes: editor.imageBytes, config: editor.config, issues: issues)
            }
        }
        .formStyle(.grouped)
    }
}

/// A four-digit hex field shown with a 0x prefix.
private struct HexField: View {
    let title: String
    @Binding var text: String
    let prompt: String

    init(_ title: String, text: Binding<String>, prompt: String) {
        self.title = title
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 2) {
                Text("0x").foregroundStyle(.secondary)
                TextField(title, text: $text, prompt: Text(prompt))
                    .labelsHidden()
                    .frame(width: 64)
                    .onChange(of: text) { _, new in
                        let cleaned = String(new.uppercased().filter(\.isHexDigit).prefix(4))
                        if cleaned != new { text = cleaned }
                    }
            }
            .monospaced()
        }
    }
}

/// A text field with a live "used / limit" count.
private struct LimitedTextField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let limit: Int

    init(_ title: String, text: Binding<String>, prompt: String, limit: Int) {
        self.title = title
        self._text = text
        self.prompt = prompt
        self.limit = limit
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: $text, prompt: Text(prompt))
                    .labelsHidden()
                Text("\(text.utf8.count)/\(limit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(text.utf8.count > limit ? .red : .secondary)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: text.utf8.count)
            }
        }
    }
}

struct IssueList: View {
    let issues: [ValidationIssue]

    var body: some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(issues) { issue in
                    Label(issue.message, systemImage: issue.severity == .error
                          ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(issue.severity == .error ? .red : .orange)
                }
            }
            .font(.callout)
        }
    }
}
