import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Measurement Log (Window ▸ Measurement Log), across the bottom of the document.

struct MeasurementLogPanel: View {
    @Bindable var doc: DocumentModel
    private var log: MeasurementLogModel { .shared }

    static func width(_ p: DataPoint?) -> CGFloat {
        switch p {
        case nil: 190
        case .dateTime, .integratedDensity, .grayMinimum, .grayMaximum, .grayMean, .grayMedian: 145
        case .document: 140
        case .scale: 190
        case .count: 55
        default: 100
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Measurement Log").font(.system(size: 11, weight: .semibold))
                Text(doc.document.scale.text).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Record Measurements") { doc.recordMeasurements() }.controlSize(.small).disabled(doc.measurementSource == nil)
                    .help(doc.measurementSource == nil ? "Select something, draw a line with the Ruler or count with the Count tool" : "Measure with the \(doc.measurementSource!.label.lowercased())")
                icon("checklist", "Select All Measurements", log.rows.isEmpty) { log.picked = Set(log.rows.map(\.id)) }
                icon("square.dashed", "Deselect All Measurements", log.picked.isEmpty) { log.picked = [] }
                icon("square.and.arrow.up", log.picked.isEmpty ? "Export All Measurements" : "Export Selected Measurements", log.rows.isEmpty) { log.export() }
                icon("trash", "Delete Selected Measurements", log.picked.isEmpty) { log.deletePicked() }
                menu
                icon("xmark", "Close the Measurement Log", false) { MeasurementLogUI.toggle() }
            }
            .padding(.horizontal, 10).frame(height: 28).background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            table
        }
        .frame(height: 190).frame(maxWidth: .infinity)
        .background(PSLook.dock)
        .onAppear { log.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in log.reload() }
    }

    private var table: some View {
        let columns = log.columns, rows = log.rows
        return GeometryReader { g in ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        let on = log.picked.contains(r.id)
                        HStack(spacing: 0) {
                            cell(r.label, nil)
                            ForEach(columns, id: \.self) { cell(r.text($0), $0) }
                        }
                        .background(on ? Color.accentColor.opacity(0.45) : i % 2 == 1 ? Color.white.opacity(0.03) : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture { log.click(r.id, NSEvent.modifierFlags) }
                        .contextMenu {
                            Button("Export Selected…") { if !on { log.picked = [r.id] }; log.export() }
                            Button("Delete") { if !on { log.picked = [r.id] }; log.deletePicked() }
                        }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : [])
                    }
                } header: {
                    HStack(spacing: 0) {
                        head("Label", nil)
                        ForEach(columns, id: \.self) { head($0.label, $0) }
                    }
                    .background(PSLook.bar)
                }
                if rows.isEmpty {
                    Text("Select something, draw a line with the Ruler or count with the Count tool, then Record Measurements (⇧⌘M).")
                        .font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            // rows few enough to fit start at the top left
            .frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
        } }
    }

    private func cell(_ t: String, _ p: DataPoint?) -> some View {
        Text(verbatim: t).font(.system(size: 11)).monospacedDigit().lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 8).frame(width: Self.width(p), height: 20, alignment: p == nil || p!.isText ? .leading : .trailing)
    }

    private func head(_ t: String, _ p: DataPoint?) -> some View {
        Button { log.sort(by: p) } label: {
            HStack(spacing: 3) {
                Text(t).lineLimit(1)
                if log.sort == .some(p) { Image(systemName: log.ascending ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold)) }
            }
            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).frame(width: Self.width(p), height: 20, alignment: p == nil || p!.isText ? .leading : .trailing)
            .overlay(alignment: .trailing) { Rectangle().fill(PSLook.line).frame(width: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Sort by \(t)")
    }

    private var menu: some View {
        Menu {
            PSMenuItem(id: "image.recordMeasurements")
            Divider()
            Button("Select All") { log.picked = Set(log.rows.map(\.id)) }.disabled(log.rows.isEmpty)
            Button("Export…") { log.export() }.disabled(log.rows.isEmpty)
            Button("Delete") { log.deletePicked() }.disabled(log.picked.isEmpty)
            Divider()
            Menu("Set Measurement Scale") { PSMenuItems(["image.measurementScaleDefault", "image.measurementScaleCustom"]) }
            Menu("Select Data Points") { PSMenuItem(id: "image.measurementDataPoints") }
            PSMenuItem(id: "image.placeScaleMarker")
        } label: { Image(systemName: "line.3.horizontal").font(.system(size: 10)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("Measurement Log menu")
        .environment(\.isMenuBar, false)
    }

    private func icon(_ s: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: s).font(.system(size: 11)).frame(width: 20, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).help(help).accessibilityLabel(help)
    }
}
