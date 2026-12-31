// FineTune/Views/Rows/DeviceInspector/DeviceInspectorInfoGrid.swift
import AppKit
import SwiftUI

/// Column-aligned info grid for the Device Inspector pane.
@MainActor
struct DeviceInspectorInfoGrid: View {
    let info: DeviceInspectorInfo
    let onSampleRateSelected: (Double) -> Void

    var body: some View {
        let layout = InfoGridLayout(info: info)
        Grid(
            alignment: .leadingFirstTextBaseline,
            horizontalSpacing: DesignTokens.Spacing.md,
            verticalSpacing: 4
        ) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                rowView(for: row)
            }
        }
    }

    @ViewBuilder
    private func rowView(for row: InfoGridLayout.Row) -> some View {
        switch row {
        case .transport(let value):
            GridRow {
                labelCell("Transport")
                valueCell(value)
            }
        case .sampleRate(let display, let isPicker, let options):
            GridRow {
                labelCell("Sample rate")
                if isPicker {
                    SampleRatePickerValue(
                        currentDisplay: display,
                        options: options,
                        onSelect: onSampleRateSelected
                    )
                    .gridColumnAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    valueCell(display)
                }
            }
        case .format(let value):
            GridRow {
                labelCell("Format")
                valueCell(value)
            }
        case .deviceID(let uid):
            GridRow {
                labelCell("Device ID")
                DeviceIDValueCell(uid: uid)
                    .gridColumnAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private func labelCell(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.leading)
    }

    @ViewBuilder
    private func valueCell(_ text: String) -> some View {
        Text(text)
            .font(.callout.monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
            .textSelection(.enabled)
            .gridColumnAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
    }
}

// MARK: - Sample-rate picker (glass button with chevron on the right)

private struct SampleRatePickerValue: View {
    let currentDisplay: String
    let options: [Double]
    let onSelect: (Double) -> Void

    @State private var isHovered = false

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { rate in
                Button(DeviceInspectorInfo.formatSampleRate(rate)) {
                    onSelect(rate)
                }
            }
        } label: {
            pickerLabel
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .background(pickerBackground)
        .overlay(pickerBorder)
        .onHover { isHovered = $0 }
        .animation(DesignTokens.Animation.hover, value: isHovered)
        .accessibilityLabel("Sample rate: \(currentDisplay). Activate to change.")
    }

    private var pickerLabel: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(currentDisplay)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: DesignTokens.Dimensions.controlHeightSmall)
        .contentShape(Capsule())
    }

    private var pickerBackground: some View {
        Capsule()
            .fill(isHovered ? DesignTokens.Colors.controlFillHover : DesignTokens.Colors.controlFill)
    }

    private var pickerBorder: some View {
        Capsule()
            .strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
    }
}

// MARK: - Device ID value cell with inline copy button

private struct DeviceIDValueCell: View {
    let uid: String

    @State private var copied = false

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(uid)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(uid)

            Button(action: copyToClipboard) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.callout)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(
                        copied
                            ? DesignTokens.Colors.accentPrimary
                            : DesignTokens.Colors.interactiveDefault
                    )
                    .contentTransition(.symbolEffect(.replace))
                    .frame(
                        width: DesignTokens.Dimensions.minTouchTarget,
                        height: DesignTokens.Dimensions.minTouchTarget
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(copied ? "Copied" : "Copy device ID")
            .accessibilityLabel(copied ? "Device ID copied" : "Copy device ID")
        }
        .accessibilityElement(children: .contain)
    }

    private func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uid, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
