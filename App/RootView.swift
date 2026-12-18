import CutmanProtocol
import SwiftUI

/// The app shell: one tab per screen. No logic lives here.
struct RootView: View {
    @State private var selection: AppTab = .videos

    var body: some View {
        TabView(selection: $selection) {
            ForEach(AppTab.allCases) { tab in
                PlaceholderScreen(tab: tab)
                    .tabItem {
                        Label(tab.title, systemImage: tab.systemImage)
                            .accessibilityIdentifier(tab.tabIdentifier)
                    }
                    .tag(tab)
            }
        }
    }
}

/// Stand-in for a screen that is not built yet: its title and one line.
struct PlaceholderScreen: View {
    let tab: AppTab

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(tab.summary)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(tab.screenIdentifier)
                if tab == .settings {
                    Text("Protocollo \(ProtocolVersion.current)")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(tab.title)
        }
    }
}

#Preview {
    RootView()
}
