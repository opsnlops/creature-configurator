import SwiftUI

/// How big the image is against what the firmware reads, plus a hex dump.
struct ImageSummary: View {
    let bytes: [UInt8]
    let config: CreatureConfig
    let issues: [ValidationIssue]

    @State private var showsBytes = false

    private var requiredEnd: Int {
        EEPROMLayout.headerSize + 3 + config.serialNumber.utf8.count + config.productName.utf8.count
            + config.manufacturer.utf8.count
    }

    var body: some View {
        let budget = EEPROMLayout.bootReadSize
        let overBudget = requiredEnd > budget

        LabeledContent("Read at Boot") {
            HStack {
                Gauge(value: Double(min(requiredEnd, budget)), in: 0...Double(budget)) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(overBudget ? .red : .accentColor)
                .frame(width: 160)
                Text("\(requiredEnd) of \(budget) bytes")
                    .monospacedDigit()
                    .foregroundStyle(overBudget ? .red : .secondary)
            }
        }
        LabeledContent("Image Size", value: "\(bytes.count) bytes")

        if issues.isEmpty {
            Label("Ready to export or program", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            IssueList(issues: issues.filter { $0.field == .image })
            if !issues.contains(where: { $0.severity == .error }) {
                Label("Ready, with warnings", systemImage: "checkmark.circle")
                    .foregroundStyle(.orange)
            }
        }

        ExpandableRow(title: "Bytes", isExpanded: $showsBytes) {
            Text(hexDump)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
    }

    /// 16 bytes per row, offsets on the left, bytes past the boot read dimmed.
    private var hexDump: AttributedString {
        var dump = AttributedString()
        for row in stride(from: 0, to: bytes.count, by: 16) {
            var offset = AttributedString(String(format: "%04X  ", row))
            offset.foregroundColor = Color.secondary
            dump += offset
            for index in row..<min(row + 16, bytes.count) {
                var byte = AttributedString(String(format: "%02X ", bytes[index]))
                if index >= EEPROMLayout.bootReadSize { byte.foregroundColor = Color.secondary.opacity(0.5) }
                dump += byte
            }
            if row + 16 < bytes.count { dump += AttributedString("\n") }
        }
        return dump
    }
}
