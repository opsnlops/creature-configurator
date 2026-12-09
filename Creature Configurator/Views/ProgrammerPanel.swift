import SwiftUI

/// The inspector: pick the programmer, program or read the EEPROM, and watch it happen.
struct ProgrammerPanel: View {

    var programmer: ProgrammerModel
    var editor: ConfigEditor

    @State private var showsLog = false

    var body: some View {
        Form {
            Section("Programmer") {
                Picker("Port", selection: Binding(get: { programmer.selectedPath },
                                                  set: { programmer.select($0) })) {
                    if programmer.selectedPath == nil {
                        Text("None").tag(String?.none)
                    }
                    ForEach(programmer.devices) { device in
                        Label(device.displayName, systemImage: device.isProgrammer ? "memorychip" : "cable.connector")
                            .tag(Optional(device.path))
                    }
                    if let path = programmer.selectedPath, programmer.selectedDevice == nil {
                        Text("\(URL(fileURLWithPath: path).lastPathComponent) (unplugged)").tag(Optional(path))
                    }
                }
                ProgrammerStatus(programmer: programmer)
            }

            Section("Progress") {
                if case .reading(let known, let length) = programmer.phase {
                    ReadingRow(known: known, length: length)
                } else {
                    ForEach(ProgrammingStep.allCases, id: \.self) { step in
                        StepRow(step: step, phase: programmer.phase)
                    }
                }
            }

            switch programmer.phase {
            case .succeeded, .readSucceeded, .failed:
                Section { ResultMessage(phase: programmer.phase) }
            case .idle, .running, .reading:
                EmptyView()
            }

            Section {
                ExpandableRow(title: "Serial Log", isExpanded: $showsLog) {
                    SerialLog(entries: programmer.log)
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaInset(edge: .bottom) {
            programButton
                .padding()
        }
    }

    private var canProgram: Bool {
        !editor.hasErrors && programmer.selectedDevice != nil && !programmer.isBusy
    }

    private var canRead: Bool {
        programmer.selectedDevice != nil && !programmer.isBusy
    }

    @ViewBuilder
    private var programButton: some View {
        if programmer.isRunning {
            Button(role: .cancel) {
                programmer.cancel()
            } label: {
                Label("Cancel", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
        } else {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        programmer.readChip(then: editor.loadFromChip)
                    } label: {
                        Label("Read", systemImage: "arrow.up.doc")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.extraLarge)
                    .disabled(!canRead)
                    .help(canRead ? "Read the configuration off the chip into the form (⌘R). Doesn't write to the chip."
                                  : "Plug in the I2C EEPROM programmer.")

                    Button {
                        programmer.program(editor.config)
                    } label: {
                        Label("Program EEPROM", systemImage: "memorychip.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                    .disabled(!canProgram)
                    .help(programHelp)
                }
            }
        }
    }

    private var programHelp: String {
        if editor.hasErrors { return "Fix the configuration's errors first." }
        if programmer.selectedDevice == nil { return "Plug in the I2C EEPROM programmer." }
        return "Load, burn and verify this configuration (⌘B)."
    }
}

private struct ResultMessage: View {
    let phase: ProgrammerModel.Phase

    var body: some View {
        switch phase {
        case .succeeded(let name, let count, let date):
            Label {
                VStack(alignment: .leading) {
                    Text("Programmed and verified \(name)")
                    Text("\(count) bytes at \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
        case .readSucceeded(let name, let count, let date):
            Label {
                VStack(alignment: .leading) {
                    Text("Read \(name.isEmpty ? "the configuration" : name) from the chip")
                    Text("\(count) bytes at \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "arrow.up.doc.fill").foregroundStyle(.blue)
            }
        case .failed(let error, _):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(error.localizedDescription)
                    if let suggestion = error.recoverySuggestion {
                        Text(suggestion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            }
        case .idle, .running, .reading:
            EmptyView()
        }
    }
}

private struct ReadingRow: View {
    let known: Int
    let length: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Reading the chip", systemImage: "arrow.up.doc")
            ProgressView(value: Double(known), total: Double(max(length, 1)))
            Text("\(known) of \(length) bytes so far")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .animation(.snappy, value: known)
    }
}

private struct ProgrammerStatus: View {
    var programmer: ProgrammerModel

    var body: some View {
        if programmer.selectedDevice == nil {
            Label("Plug in the I2C EEPROM Programmer", systemImage: "cable.connector.slash")
                .foregroundStyle(.secondary)
        } else if programmer.isIdentifying {
            Label {
                Text("Checking…")
            } icon: {
                ProgressView().controlSize(.small)
            }
            .foregroundStyle(.secondary)
        } else if let info = programmer.info {
            LabeledContent("Firmware", value: info.version)
            LabeledContent("Up", value: Duration.milliseconds(info.uptime)
                .formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))
        } else if let error = programmer.infoError {
            VStack(alignment: .leading, spacing: 2) {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if let suggestion = error.recoverySuggestion {
                    Text(suggestion).font(.caption).foregroundStyle(.secondary)
                }
                Button("Try Again") { Task { await programmer.identify() } }
                    .buttonStyle(.link)
            }
        }
    }
}

private struct StepRow: View {
    let step: ProgrammingStep
    let phase: ProgrammerModel.Phase

    private enum StepState { case pending, active, done, failed }

    private var state: StepState {
        let current: ProgrammingStep
        switch phase {
        case .idle, .reading, .readSucceeded:
            return .pending
        case .succeeded:
            return .done
        case .running(let step):
            current = step
        case .failed(_, let step):
            guard let step else { return .pending }
            current = step
        }
        if step < current { return .done }
        if step > current { return .pending }
        if case .failed = phase { return .failed }
        return .active
    }

    var body: some View {
        HStack {
            Label(step.title, systemImage: step.systemImage)
            Spacer()
            switch state {
            case .pending:
                Image(systemName: "circle").foregroundStyle(.tertiary)
            case .active:
                ProgressView().controlSize(.small)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .transition(.symbolEffect(.drawOn))
            case .failed:
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
        }
        .foregroundStyle(state == .pending ? .secondary : .primary)
        .animation(.snappy, value: state)
    }
}

private struct SerialLog: View {
    let entries: [ProgrammerLogEntry]

    var body: some View {
        if entries.isEmpty {
            Text("Nothing yet.")
                .foregroundStyle(.secondary)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(prefix(entry.kind))
                                    .foregroundStyle(color(entry.kind))
                                Text(entry.text)
                                    .foregroundStyle(entry.kind == .note ? .secondary : .primary)
                            }
                            .id(entry.id)
                        }
                    }
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 180)
                .onChange(of: entries.last?.id) { _, last in
                    if let last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }

    private func prefix(_ kind: ProgrammerLogEntry.Kind) -> String {
        switch kind {
        case .sent: "→"
        case .received: "←"
        case .note: "•"
        }
    }

    private func color(_ kind: ProgrammerLogEntry.Kind) -> Color {
        switch kind {
        case .sent: .blue
        case .received: .green
        case .note: .secondary
        }
    }
}
