import SwiftUI

enum AppTab: Hashable { case library, discover, updates, browse, more }

/// Five tabs: Library · Discover · Updates · Browse · More (History lives at the top of More: the iPhone tab bar
/// holds five).
struct RootView: View {
    @State private var routers: [AppTab: TabRouter] = [
        .library: TabRouter(), .discover: TabRouter(), .updates: TabRouter(), .browse: TabRouter(), .more: TabRouter(),
    ]
    @Environment(\.modelContext) private var context
    @State private var debugReader: ReaderRoute?
    @State private var tab: AppTab = {
        #if DEBUG
        return DebugHooks.initialTab ?? .library
        #else
        return .library
        #endif
    }()

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "books.vertical", value: .library) {
                TabStack(router: routers[.library]!) { LibraryView() }
            }
            Tab("Discover", systemImage: "sparkles", value: .discover) {
                TabStack(router: routers[.discover]!) { DiscoverTab() }
            }
            Tab("Updates", systemImage: "bell.badge", value: .updates) {
                TabStack(router: routers[.updates]!) { UpdatesView() }
            }
            Tab("Browse", systemImage: "safari", value: .browse) {
                TabStack(router: routers[.browse]!) { BrowseView() }
            }
            Tab("More", systemImage: "ellipsis", value: .more) {
                TabStack(router: routers[.more]!) { MoreView() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .bottom) { LibraryRemovalBanner() }
        .animation(.snappy, value: LibraryRemoval.shared.pending?.id)
        #if DEBUG
        .task { debugReader = await DebugHooks.readerTestRoute(context: context) }
        .task { await DebugHooks.pushIfRequested(routers[tab]!, context: context) }
        .fullScreenCover(item: $debugReader) { ReaderView(route: $0) }
        #endif
    }
}

/// Owns one tab's navigation path. Screens push with `router.push(...)` and never use item-based
/// `navigationDestination(item:)`. Mixing item- and value-based navigation in one stack made SwiftUI
/// re-push the item destination on top of a pushed page (Browse → Latest → title showed the catalog again).
@MainActor
@Observable
final class TabRouter {
    var path = NavigationPath()
    func push<V: Hashable>(_ value: V) { path.append(value) }
    func popToRoot() { path = NavigationPath() }
}

/// A tab's NavigationStack with every app-wide destination registered once, at the root.
struct TabStack<Root: View>: View {
    @Bindable var router: TabRouter
    @ViewBuilder var root: () -> Root

    var body: some View {
        NavigationStack(path: $router.path) {
            root()
                .navigationDestination(for: MangaRoute.self) { MangaDetailView(route: $0) }
                .navigationDestination(for: SourceRoute.self) { SourceBrowseView(route: $0) }
                .navigationDestination(for: GlobalSearchRoute.self) { GlobalSearchView(query: $0.query, alternatives: $0.alternatives) }
                .navigationDestination(for: AniListRoute.self) { AniListDetailView(id: $0.id) }
                .navigationDestination(for: AniListListRoute.self) { DiscoverListView(route: $0) }
                .navigationDestination(for: MigrateRoute.self) { MigrateView(route: $0) }
                .navigationDestination(for: MergeRoute.self) { MergeView(route: $0) }
                .navigationDestination(for: UpcomingRoute.self) { _ in UpcomingView() }
                .navigationDestination(for: BatchMigrateRoute.self) { BatchMigrateView(route: $0) }
                .navigationDestination(for: CategoriesRoute.self) { _ in CategoriesView() }
                .navigationDestination(for: SourceSettingsRoute.self) { SourceSettingsView(sourceId: $0.sourceId) }
        }
        .environment(router)
    }
}

struct GlobalSearchRoute: Hashable {
    let query: String
    /// Other names to try on sources that find nothing for `query` (AniList's alternative titles).
    var alternatives: [String] = []
}
struct MigrateRoute: Hashable { let mangaKey: String }
/// Value routes on the shared path: `navigationDestination(isPresented:)` mixed with the path-based stack sent
/// SwiftUI into an endless update loop (watchdog kill when opening Edit categories).
struct CategoriesRoute: Hashable {}
struct SourceSettingsRoute: Hashable { let sourceId: String }

/// Navigation targets shared by every tab.
struct MangaRoute: Hashable {
    let sourceId: String
    let url: String
    let title: String
    let cover: String?
    var memo: String? = nil
}

struct SourceRoute: Hashable {
    let sourceId: String
    var initialQuery: String? = nil
}

struct ReaderRoute: Hashable, Identifiable {
    let mangaKey: String
    let chapterURL: String
    var id: String { mangaKey + chapterURL }
}
