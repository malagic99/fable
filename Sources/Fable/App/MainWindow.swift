import SwiftUI

/// The app. Started by ``FableMain``, unless Fable was run as a command.
struct FableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var fable = FableManagers()

    init() { FableManagers.takeDataFolder() }

    var body: some Scene {
        WindowGroup {
            MainWindow()
                .startingFable(fable, .classic)
                .wired(fable)
        }
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
        }
    }
}

struct MainWindow: View {
    static let minimumSize = CGSize(width: 980, height: 560)
    static let classicMinimumWidth: CGFloat = 1080
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var onboardingState: OnboardingState
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var themeStore: ThemeStore

    private var isGamer: Bool { settingsManager.settings.interfaceStyle == .gamer }
    private var skin: FableSkin { themeStore.skin(id: settingsManager.settings.activeThemeID) }

    var body: some View {
        VStack(spacing: 0) {
            AppUpdateBanner()
            if isGamer {
                GamerHomeView()
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                } detail: {
                    MainContentView()
                }
            }
        }
        // Theme layer: background image (custom pick wins over the theme's own)
        // under a window-tint wash, behind everything.
        .background {
            ZStack {
                if let image = themeStore.backgroundImage(
                    for: skin, customPath: settingsManager.settings.customBackgroundPath
                ) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .opacity(0.35)
                }
                if let tint = skin.windowTint {
                    tint.opacity(skin.windowTintOpacity)
                }
            }
            .ignoresSafeArea()
        }
        .tint(skin.accent ?? .accentColor)
        .environment(\.fableGradient, skin.gradient)
        .environment(\.fableWindowTinted,
                     skin.windowTint != nil || settingsManager.settings.customBackgroundPath != nil)
        .preferredColorScheme(settingsManager.settings.appearance.colorScheme)
        .toastOverlay()
        // Sized to what the widest page needs, the games wall with its filters
        // and panel, because a minimum the app can't draw is worse than a
        // larger one. The classic face has its sidebar beside that.
        // WindowLayoutTests measures it.
        .frame(minWidth: isGamer ? Self.minimumSize.width : Self.classicMinimumWidth,
               minHeight: Self.minimumSize.height)
        .navigationTitle(isGamer ? "" : appState.selectedSection.title)
        .sheet(isPresented: Binding(
            get: { onboardingState.isShowingWizard },
            set: { newValue in
                if !newValue { onboardingState.hasCompleted = true }
            }
        )) {
            OnboardingView()
        }
    }
}
