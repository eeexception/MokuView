import SwiftUI

struct TreeNavigationView: View {
    let rootNode: DirNode
    /// `FileStore.treeRevision` — forces a refresh when the (non-observable) tree changes.
    let revision: Int
    let store: FileStore
    @Binding var selection: String?
    @Binding var expandedIds: Set<String>
    let onVolumeSelect: (URL) -> Void
    let onRequestTrash: (DirNode) -> Void
    
    @State private var volumes: [VolumeInfo] = []
    
    var body: some View {
        List(selection: $selection) {
            Section("Current Scan") {
                RecursiveTreeView(node: rootNode, parentSize: rootNode.totals.size, revision: revision, selection: $selection, expandedIds: $expandedIds, onRequestTrash: onRequestTrash)
            }
            
            Section("Connected Disks") {
                ForEach(volumes) { volume in
                    VolumeRowView(volume: volume)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onVolumeSelect(volume.url)
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear {
            volumes = VolumesHelper.getMountedVolumes(provider: store.provider)
        }
    }
}

struct VolumeRowView: View {
    let volume: VolumeInfo
    
    var body: some View {
        HStack {
            Image(systemName: "externaldrive.fill")
                .foregroundColor(.accentColor)
                .font(.title3)
            VStack(alignment: .leading, spacing: UIConstants.General.smallSpacing) {
                Text(volume.name).bold().lineLimit(1)
                
                HStack {
                    Text("\(ByteCountFormatter.formattedSize(volume.availableCapacity)) free / \(ByteCountFormatter.formattedSize(volume.totalCapacity))")
                    Spacer()
                    Text(String(format: "%.0f%%", volume.percentageFree * 100))
                }
                .font(.caption2)
                .foregroundColor(.secondary)
                
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.3))
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: geometry.size.width * CGFloat(1.0 - volume.percentageFree))
                    }
                }
                .frame(height: UIConstants.Tree.progressBarHeight)
                .cornerRadius(UIConstants.Tree.cornerRadius)
            }
            Spacer()
        }
        .padding(.vertical, UIConstants.Tree.rowVerticalPaddingVolume)
    }
}

/// The sidebar shows the summary tree: folders only, and only those big enough to matter.
struct RecursiveTreeView: View {
    let node: DirNode
    let parentSize: Int64
    let revision: Int
    @Binding var selection: String?
    @Binding var expandedIds: Set<String>
    let onRequestTrash: (DirNode) -> Void
    
    var body: some View {
        let id = node.id
        let children = node.children
        Group {
            if !children.isEmpty {
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { expandedIds.contains(id) },
                        set: { isExpanded in
                            if isExpanded { expandedIds.insert(id) }
                            else { expandedIds.remove(id) }
                        }
                    )
                ) {
                    ForEach(children) { child in
                        RecursiveTreeView(node: child, parentSize: node.totals.size, revision: revision, selection: $selection, expandedIds: $expandedIds, onRequestTrash: onRequestTrash)
                    }
                    if node.prunedFolders > 0 {
                        Text("+ \(node.prunedFolders) small folders")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .help("Folders too small to list here. Their size is included in the parent; open the parent to see them.")
                    }
                } label: {
                    row(id: id)
                }
                .tag(id)
            } else {
                row(id: id)
                    .tag(id)
            }
        }
    }
    
    private func row(id: String) -> some View {
        TreeRowContent(name: node.name, size: node.totals.size, parentSize: parentSize)
            .contentShape(Rectangle())
            .onTapGesture { selection = id }
            .contextMenu {
                Button("Show in Finder") { Actions.showInFinder(path: id) }
                Button("Copy folder path") { Actions.copyPaths([id]) }
                // The scan root itself cannot be trashed.
                if !node.isRoot {
                    Divider()
                    Button("Move to Trash", role: .destructive) {
                        onRequestTrash(node)
                    }
                }
            }
    }
}

struct TreeRowContent: View {
    let name: String
    let size: Int64
    let parentSize: Int64
    
    var body: some View {
        HStack {
            Image(systemName: "folder.fill")
                .foregroundColor(.blue)
            Text(name)
                .lineLimit(1)
            Spacer()
            Text(ByteCountFormatter.formattedSize(size))
                .font(.caption)
                .foregroundColor(.secondary)
            
            // Progress Bar representing percentage of parent
            let percentage = parentSize > 0 ? min(1.0, Double(size) / Double(parentSize)) : 0.0
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.3))
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width * CGFloat(percentage))
                }
            }
            .frame(width: UIConstants.Tree.progressBarWidth, height: UIConstants.Tree.progressBarHeight)
            .cornerRadius(UIConstants.Tree.cornerRadius)
        }
        .padding(.vertical, UIConstants.Tree.rowVerticalPadding)
    }
}
