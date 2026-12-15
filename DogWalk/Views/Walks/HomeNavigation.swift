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

    /// The live page and the miniature each supply their data-dependent modules.
    /// Both use the same order, column boundaries and width for an unpaired item.
    static func packedRows(
        _ visible: [PhoneHomeModuleConfig],
        simpleHome: Bool,
        allowsTwoColumns: Bool
    ) -> [[PhoneHomeModuleConfig]] {
        var modules = visible.filter { module in
            guard module.enabled else { return false }
            if module.kind == .greetingHeader {
                return !simpleHome && !(module.isElementHidden("headline") && module.isElementHidden("subtitle"))
            }
            return true
        }
        if simpleHome,
           let weather = modules.firstIndex(where: { $0.kind == .weatherPawTip }),
           let quick = modules.firstIndex(where: { $0.kind == .quickActions }), weather < quick {
            let item = modules.remove(at: weather)
            modules.insert(item, at: quick)
        }
        return PhoneHomeModuleConfig.packedRows(modules, allowsTwoColumns: allowsTwoColumns).map { row in
            guard row.count == 1, var item = row.first else { return row }
            item.columnSpan = 2
            return [item]
        }
    }
}
