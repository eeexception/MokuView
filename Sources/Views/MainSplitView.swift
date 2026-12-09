import SwiftUI

struct MainSplitView: View {
    let model: AppModel
    @State private var isSidebarVisible = true
    
    var body: some View {
        let store = model.store
        let navigation = model.navigation
        let navigationState = model.navigationState
        let trashState = model.trashState
        // Nodes are not observable; depending on the revision redraws the tree-driven views.
        let revision = store.treeRevision
        let currentPath = navigationState.selection ?? store.rootNode?.path ?? "/"

        VStack(spacing: 0) {
            TopBarView(
                totals: model.listingState.directoryTotals,
                modificationDate: store.modificationDate(forPath: currentPath),
                pathString: currentPath,
                canGoBack: navigation.canGoBack,
                canGoUp: navigation.canGoUp,
                canRefresh: !store.isScanning,
                onBack: { navigation.goBack() },
                onUp: { navigation.goUp() },
                onPathSubmit: { submitPath($0) },
                onRefresh: {
                    // Rescan the subtree if it is part of the summary tree; small folders are simply re-read.
                    store.rescan(path: currentPath) { model.listing.reload() }
                }
            )
            .id(currentPath)

            HSplitView {
                if let root = store.rootNode, isSidebarVisible {
                    TreeNavigationView(
                        rootNode: root,
                        revision: revision,
                        store: store,
                        selection: Binding(
                            get: { navigationState.selection },
                            set: { if let path = $0 { navigation.setSelection(path) } }
                        ),
                        expandedIds: Binding(
                            get: { navigationState.expandedIds },
                            set: { navigation.setExpandedIds($0) }
                        ),
                        onVolumeSelect: { model.scan($0) },
                        onRequestTrash: { model.trash.requestTrash(node: $0) }
                    )
                    .frame(
                        minWidth: UIConstants.Sidebar.minWidth,
                        idealWidth: UIConstants.Sidebar.idealWidth,
                        maxWidth: UIConstants.Sidebar.maxWidth,
                        maxHeight: .infinity
                    )
                }

                PieChartAnalysisView(
                    listing: model.listingState,
                    state: model.pieChartState,
                    controller: model.pieChart,
                    isScanning: store.isScanning,
                    onToggleSidebar: { isSidebarVisible.toggle() },
                    onOpen: { name in
                        navigation.setSelection(PathUtil.join(currentPath, name))
                    },
                    onRequestTrash: { items in
                        model.trash.requestTrash(items: items, inDirectory: currentPath)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            StatusBarContainer(store: store)
        }
        // Sizes shown in the listing come from the tree: refresh them when it changes.
        .onChange(of: revision) { model.listing.treeDidChange() }
        .onChange(of: store.isScanning) { model.listing.treeDidChange() }
        .onChange(of: navigationState.selection) { model.pieChart.setListSelection([]) }
        .confirmationDialog(
            "Move to Trash?",
            isPresented: Binding(
                get: { trashState.showTrashConfirmation },
                set: { if !$0 { model.trash.cancelTrash() } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move \(trashState.requests.count > 1 ? "\(trashState.requests.count) items" : "\"\(trashState.requests.first?.name ?? "")\"") to Trash", role: .destructive) {
                model.trash.confirmTrash()
            }
            Button("Cancel", role: .cancel) {
                model.trash.cancelTrash()
            }
        } message: {
            if trashState.requests.count == 1 {
                Text("This will move \"\(trashState.requests.first?.name ?? "")\" to the Trash.")
            } else {
                Text("This will move \(trashState.requests.count) items to the Trash.")
            }
        }
        .alert("Error", isPresented: Binding(
            get: { trashState.showTrashError },
            set: { if !$0 { model.trash.dismissTrashError() } }
        )) {
            Button("OK") { model.trash.dismissTrashError() }
        } message: {
            Text(trashState.trashError ?? "An unknown error occurred.")
        }
    }
    
    /// Path typed into the address bar: open it if it is inside the scan, otherwise scan it.
    private func submitPath(_ rawPath: String) {
        let path = PathUtil.normalized(rawPath)
        guard let url = Actions.existingDirectoryURL(atPath: path) else { return }
        if model.store.contains(path: path) {
            model.navigation.setSelection(path)
        } else {
            model.scan(url)
        }
    }
}
