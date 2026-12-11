import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        _ = PlayerStore.shared
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var observerToken: UUID?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = RootTabBarController()
        self.window = window
        applyWindowTheme(PlayerStore.shared.state)
        window.makeKeyAndVisible()

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.contains(.theme) {
                self?.applyWindowTheme(PlayerStore.shared.state)
            }
        }

        if let url = connectionOptions.urlContexts.first?.url {
            openIncomingAudioURL(url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url {
            openIncomingAudioURL(url)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
            observerToken = nil
        }
    }

    private func openIncomingAudioURL(_ url: URL) {
        let path = BookmarkManager.shared.retainAccess(to: url, persistBookmark: false)
        PlayerStore.shared.openFile(path)
    }

    private func applyWindowTheme(_ state: AppState) {
        let palette = ThemePalette(state: state)
        window?.overrideUserInterfaceStyle = palette.userInterfaceStyle
        window?.tintColor = palette.accent
    }
}
