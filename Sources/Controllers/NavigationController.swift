import Foundation

/// Moves between directories. Locations are plain paths, so they stay valid across rescans.
@MainActor
final class NavigationController {
    let state: NavigationState
    let store: FileStore
    let listing: ListingController
    
    private let maxHistorySize = 100
    
    init(state: NavigationState, store: FileStore, listing: ListingController) {
        self.state = state
        self.store = store
        self.listing = listing
    }
    
    var canGoBack: Bool { !state.history.isEmpty }
    
    var canGoUp: Bool {
        guard let selection = state.selection, let root = store.rootNode?.path else { return false }
        return selection != root && PathUtil.isPath(selection, inside: root)
    }
    
    func goBack() {
        while let last = state.history.popLast() {
            if last != state.selection, store.contains(path: last) {
                select(last, recordHistory: false)
                return
            }
        }
    }
    
    func goUp() {
        guard canGoUp, let selection = state.selection else { return }
        setSelection(PathUtil.parent(of: selection))
    }
    
    func setSelection(_ path: String?) {
        select(path, recordHistory: true)
    }
    
    /// Starts over on a new tree (e.g. after scanning another volume).
    func reset(to path: String?) {
        state.history.removeAll()
        state.expandedIds.removeAll()
        state.selection = nil
        select(path, recordHistory: false)
    }
    
    /// Leaves every location at or below `path` (it was removed), falling back to its parent.
    func locationRemoved(_ path: String) {
        state.history.removeAll { PathUtil.isPath($0, inside: path) }
        state.expandedIds = state.expandedIds.filter { !PathUtil.isPath($0, inside: path) }
        if let selection = state.selection, PathUtil.isPath(selection, inside: path) {
            select(PathUtil.parent(of: path), recordHistory: false)
        }
    }
    
    func setExpandedIds(_ ids: Set<String>) {
        state.expandedIds = ids
    }
    
    private func select(_ path: String?, recordHistory: Bool) {
        if recordHistory, let old = state.selection, old != path {
            state.history.append(old)
            if state.history.count > maxHistorySize {
                state.history.removeFirst(state.history.count - maxHistorySize)
            }
        }
        
        state.selection = path
        
        if let path, let root = store.rootNode?.path {
            state.expandedIds.formUnion(PathUtil.chain(from: root, to: path))
        }
        listing.show(path: path)
    }
}
