import SwiftUI
import Charts

/// Chart and table for the directory currently being viewed.
struct PieChartAnalysisView: View {
    let listing: ListingState
    @Bindable var state: PieChartState
    let controller: PieChartController
    let isScanning: Bool
    let onToggleSidebar: () -> Void
    /// Opens the sub-directory with the given name.
    let onOpen: (String) -> Void
    let onRequestTrash: ([ListedItem]) -> Void
    
    var body: some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: UIConstants.General.smallSpacing) {
                    Button(action: onToggleSidebar) {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(.plain)
                    .font(UIConstants.IconButton.font)
                    .foregroundColor(UIConstants.IconButton.foregroundColor)
                    .frame(
                        width: UIConstants.IconButton.frameSize,
                        height: UIConstants.IconButton.frameSize,
                        alignment: .center
                    )
                    .help("Toggle Sidebar")
                    
                    Toggle("Show Free Space", isOn: Binding(
                        get: { state.includeFreeSpace },
                        set: { controller.toggleFreeSpace($0) }
                    ))
                }
                Spacer()
            }
            .padding(.bottom, UIConstants.General.smallSpacing)
            
            if let path = listing.path {
                if listing.isUnreadable {
                    placeholder("This folder cannot be read.\nIt may have been removed, or macOS denied access (grant Full Disk Access in System Settings → Privacy & Security).")
                } else if listing.items.isEmpty {
                    if listing.isLoading {
                        ProgressView("Loading...")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        placeholder("Empty Directory")
                    }
                } else {
                    content(path: path)
                }
            } else {
                placeholder("Select a folder to view analysis")
            }
        }
        .padding()
    }
    
    @ViewBuilder
    private func content(path: String) -> some View {
        let displayItems = controller.displayItems(listing.items, path: path)
        let slices = controller.chartSlices(from: displayItems)
        let totalChartSize = displayItems.reduce(Int64(0)) { $0 + $1.size }
        let labelThreshold = Int64(Double(totalChartSize) / UIConstants.PieChart.smallSliceThreshold)
        
        if slices.isEmpty {
            placeholder(isScanning ? "Scanning…" : "Nothing here takes up space")
        } else {
            Chart(slices) { slice in
                let sector = SectorMark(
                    angle: .value("Size", slice.size),
                    innerRadius: .ratio(UIConstants.PieChart.innerRadiusRatio),
                    angularInset: UIConstants.PieChart.angularInset
                )
                switch slice.kind {
                case .freeSpace:
                    sector
                        .foregroundStyle(Color.green.opacity(0.8))
                        .annotation(position: .overlay) { sliceLabel(slice, threshold: labelThreshold) }
                case .other:
                    sector
                        .foregroundStyle(Color.gray.opacity(0.6))
                        .annotation(position: .overlay) { sliceLabel(slice, threshold: labelThreshold) }
                case .item:
                    sector
                        .foregroundStyle(by: .value("Name", slice.label))
                        .annotation(position: .overlay) { sliceLabel(slice, threshold: labelThreshold) }
                }
            }
            .chartLegend(position: .trailing)
            .chartAngleSelection(value: Binding(
                get: { state.selectedAngle },
                set: { controller.setAngleSelection($0) }
            ))
            .onTapGesture {
                if let name = controller.handleAngleSelection(slices: slices) {
                    onOpen(name)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
        
        Table(of: ListedItem.self, selection: Binding(
            get: { state.listSelection },
            set: { controller.setListSelection($0) }
        )) {
            TableColumn("Name") { item in
                HStack(spacing: UIConstants.Tree.iconTextSpacing) {
                    switch item.kind {
                    case .freeSpace:
                        Image(systemName: "circle.dashed").foregroundColor(.green)
                    case .directory:
                        Image(systemName: "folder.fill").foregroundColor(.blue)
                    case .file:
                        Image(systemName: "doc.text.fill").foregroundColor(.primary)
                    }
                    Text(item.name)
                        .foregroundColor(item.kind == .freeSpace ? .green : .primary)
                }
            }
            TableColumn("Logical Size") { item in
                Text(item.totals.map { ByteCountFormatter.formattedSize($0.logicalSize) } ?? "…")
                    .monospacedDigit()
            }
            TableColumn("Allocated") { item in
                Text(item.totals.map { ByteCountFormatter.formattedSize($0.size) } ?? "…")
                    .monospacedDigit()
            }
            TableColumn("Files") { item in
                Text(item.kind == .freeSpace ? "-" : (item.totals.map { "\($0.files)" } ?? "…"))
                    .monospacedDigit()
            }
            TableColumn("Folders") { item in
                Text(item.kind == .freeSpace ? "-" : (item.totals.map { "\($0.folders)" } ?? "…"))
                    .monospacedDigit()
            }
            TableColumn("% of Parent") { item in
                let percentage = totalChartSize > 0 ? (Double(item.size) / Double(totalChartSize)) : 0.0
                Text(String(format: "%.1f %%", percentage * 100))
                    .monospacedDigit()
            }
            TableColumn("Attributes") { item in
                if item.kind == .freeSpace {
                    Text("-")
                } else {
                    Text(controller.permissions(of: item, inDirectory: path))
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
        } rows: {
            ForEach(displayItems) { item in
                TableRow(item)
            }
        }
        .contextMenu(forSelectionType: ListedItem.ID.self) { ids in
            let selected = displayItems.filter { ids.contains($0.id) && $0.kind != .freeSpace }
            if selected.count == 1, let item = selected.first {
                Button("Show in Finder") {
                    Actions.showInFinder(path: PathUtil.join(path, item.id))
                }
                Button("Copy file path") {
                    Actions.copyPaths([PathUtil.join(path, item.id)])
                }
                Divider()
                Button("Move to Trash", role: .destructive) {
                    onRequestTrash([item])
                }
            } else if selected.count > 1 {
                Button("Copy \(selected.count) item paths") {
                    Actions.copyPaths(selected.map { PathUtil.join(path, $0.id) })
                }
                Divider()
                Button("Move \(selected.count) items to Trash", role: .destructive) {
                    onRequestTrash(selected)
                }
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first, let item = displayItems.first(where: { $0.id == id }), item.isDirectory {
                onOpen(item.id)
            }
        }
    }
    
    private func placeholder(_ text: String) -> some View {
        Text(text)
            .multilineTextAlignment(.center)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    @ViewBuilder
    private func sliceLabel(_ slice: ChartSlice, threshold: Int64) -> some View {
        if slice.size > threshold {
            Text(slice.label)
                .font(.caption)
                .lineLimit(1)
                .foregroundColor(.white)
        }
    }
}
