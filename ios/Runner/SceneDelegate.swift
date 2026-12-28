import Flutter
import UIKit
import app_links

class SceneDelegate: FlutterSceneDelegate {
  // Handle the login URL once, independently of plugin dispatch order.
  // app_links buffers the first URL until the initialized client subscribes.
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    AppLinks.shared.enabled = false
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    deliverLogin(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: contexts)
    deliverLogin(contexts)
  }

  private func deliverLogin(_ contexts: Set<UIOpenURLContext>) {
    guard contexts.count == 1, let url = contexts.first?.url,
          url.scheme == "trace", url.host == "login" else { return }
    #if DEBUG && targetEnvironment(simulator)
      let tmp = FileManager.default.temporaryDirectory
      if FileManager.default.fileExists(atPath: tmp.appendingPathComponent("fixture-mode").path) {
        try? Data("ok".utf8).write(to: tmp.appendingPathComponent("fixture-scene"))
      }
    #endif
    AppLinks.shared.handleLink(url: url)
  }
}
