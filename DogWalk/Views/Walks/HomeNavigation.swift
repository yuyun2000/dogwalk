import DogWalkCore

/// Hiding a tab changes only its place in the navigation. The dashboard
/// always links to the original screen, including from custom card actions.
struct HomeNavigation {
    enum Page: Hashable { case footprints, dogs }
    enum Destination: Equatable {
        case tab(AppTabKind)
        case push(Page)
    }

    private let visible: Set<AppTabKind>
    let moreActions: [AgentAppActionKind]

    init(layout: AgentUILayoutSpec) {
        let tabs = Set(layout.effectiveNavigationTabs.filter(\.enabled).map(\.kind))
        visible = tabs
        var actions = layout.phoneChrome?.toolbarActions ?? [.openStats, .openManualWalk]
        if !tabs.contains(.footprints), !actions.contains(.openFootprints) { actions.append(.openFootprints) }
        if !tabs.contains(.dogs), !actions.contains(.openDogs) { actions.append(.openDogs) }
        moreActions = actions
    }

    func destination(for tab: AppTabKind) -> Destination {
        if !visible.contains(tab) {
            if tab == .footprints { return .push(.footprints) }
            if tab == .dogs { return .push(.dogs) }
        }
        return .tab(tab)
    }
}
