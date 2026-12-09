import Foundation

@MainActor
final class TrashController {
    let state: TrashState
    let store: FileStore
    let navigation: NavigationController
    
    init(state: TrashState, store: FileStore, navigation: NavigationController) {
        self.state = state
        self.store = store
        self.navigation = navigation
    }
    
    /// Asks for confirmation to trash rows of the directory at `parentPath`.
    func requestTrash(items: [ListedItem], inDirectory parentPath: String) {
        request(items.filter { $0.kind != .freeSpace }.map {
            TrashRequest(name: $0.id, isDirectory: $0.isDirectory, parentPath: parentPath, totals: $0.totals)
        })
    }
    
    /// Asks for confirmation to trash a directory of the sidebar tree.
    func requestTrash(node: DirNode) {
        // The scan root itself is never trashable.
        guard !node.isRoot, let parent = node.parent else { return }
        request([TrashRequest(name: node.name, isDirectory: true, parentPath: parent.path, totals: node.isComplete ? node.totals : nil)])
    }
    
    func confirmTrash() {
        var errors: [String] = []
        
        for request in state.requests {
            do {
                try store.provider.trashItem(at: request.url, resultingItemURL: nil)
            } catch {
                errors.append("\(request.name): \(error.localizedDescription)")
                continue
            }
            // The tree is updated in place — no rescan needed.
            store.itemRemoved(named: request.name, isDirectory: request.isDirectory, totals: request.totals, fromDirectory: request.parentPath)
            if request.isDirectory {
                navigation.locationRemoved(request.path)
            }
        }
        state.requests = []
        state.showTrashConfirmation = false
        navigation.listing.reload()
        
        if !errors.isEmpty {
            state.trashError = errors.joined(separator: "\n")
            state.showTrashError = true
        }
    }
    
    func cancelTrash() {
        state.requests = []
        state.showTrashConfirmation = false
    }
    
    func dismissTrashError() {
        state.trashError = nil
        state.showTrashError = false
    }
    
    private func request(_ requests: [TrashRequest]) {
        guard !requests.isEmpty else { return }
        state.requests = requests
        state.showTrashConfirmation = true
    }
}
