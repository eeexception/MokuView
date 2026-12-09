import SwiftUI
import AppKit

/// Wires states and controllers together once; views receive this bundle.
@MainActor
final class AppModel {
    let store = FileStore()
    let navigationState = NavigationState()
    let listingState = ListingState()
    let trashState = TrashState()
    let pieChartState = PieChartState()
    
    let listing: ListingController
    let navigation: NavigationController
    let trash: TrashController
    let pieChart: PieChartController
    
    init() {
        listing = ListingController(state: listingState, store: store)
        navigation = NavigationController(state: navigationState, store: store, listing: listing)
        trash = TrashController(state: trashState, store: store, navigation: navigation)
        pieChart = PieChartController(state: pieChartState, store: store)
    }
    
    /// Scans `url` and shows its root.
    func scan(_ url: URL) {
        store.startScan(url: url)
        navigation.reset(to: store.rootNode?.path)
    }
}

@main
struct MokuViewApp: App {
    @State private var model = AppModel()
    
    /// The app is also the host process of the unit tests; don't crawl the disk then.
    private static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        Window("Moku View", id: "main") {
            Group {
                if model.store.rootNode != nil {
                    MainSplitView(model: model)
                } else {
                    VStack(spacing: UIConstants.General.xlSpacing) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading Macintosh HD...")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear {
                        guard !Self.isRunningTests else { return }
                        model.scan(URL(fileURLWithPath: "/"))
                    }
                }
            }
            .frame(minWidth: UIConstants.Window.minWidth, minHeight: UIConstants.Window.minHeight)
        }
    }
}
