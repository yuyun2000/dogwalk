import SwiftUI

/// Apply the tint and canvas at the screen boundary. Keep UIKit's native
/// navigation, accessibility, edit mode, swipe and destructive button styles.
private struct DogWalkPage: ViewModifier {
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: scheme)
        content
            .tint(palette.accent)
            .dogWalkCanvas(palette)
    }
}

extension View {
    func dogWalkPage() -> some View {
        modifier(DogWalkPage())
    }
}

/// Set row backgrounds inside the container. A background on Form/List
/// itself is covered by both the scroll layer and the default white rows.
struct DogWalkForm<Content: View>: View {
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: () -> Content

    var body: some View {
        let palette = DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: scheme)
        Form {
            content().listRowBackground(palette.card)
        }
        .scrollContentBackground(.hidden)
        .tint(palette.accent)
        .dogWalkCanvas(palette)
    }
}

struct DogWalkList<Content: View>: View {
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.colorScheme) private var scheme
    /// Keep a single continuous gradient when the list shares a page with a header.
    var embedded = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let palette = DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: scheme)
        let rows = List {
            content().listRowBackground(palette.card)
        }
        .scrollContentBackground(.hidden)
        .tint(palette.accent)

        if embedded {
            rows
        } else {
            rows.dogWalkCanvas(palette)
        }
    }
}
