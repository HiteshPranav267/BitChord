#if os(iOS)
import CarPlay
import UIKit

/// The car's screen. Named for Objective-C because `Info.plist` asks for it by
/// name, and the module's own name is not something a plist should depend on.
@objc(BitChordCarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayCoordinator?

    /// Whether a car is showing BitChord. The phone's own window is in the
    /// background then, which must not be read as the listener leaving.
    private(set) static var connected = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        Self.connected = true
        let coordinator = CarPlayCoordinator(interface: interfaceController)
        self.coordinator = coordinator
        coordinator.start()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        Self.connected = false
        coordinator?.stop()
        coordinator = nil
    }
}

/// Whether the installed copy is allowed on a car's screen.
///
/// Apple grants that per developer account, and the grant travels in the
/// profile the copy was signed with. Without it iOS leaves the icon out of the
/// car and says nothing, so Settings says it instead.
enum CarPlayPermission {
    static let entitlement = "com.apple.developer.carplay-audio"

    static let granted: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        return isGranted(inProfile: data)
        #endif
    }()

    static func isGranted(inProfile data: Data) -> Bool {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return false }
        return entitlements[entitlement] as? Bool ?? false
    }
}
#endif
