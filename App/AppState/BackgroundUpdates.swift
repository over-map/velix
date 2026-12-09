import BackgroundTasks
import UIKit

/// Pack updates with the phone locked (Filippo, 8 Dec). Files download in a background URLSession
/// (``BackgroundPackDownloader``), but verifying and unpacking them, a few hundred MB for a region's routing tiles,
/// needs Velix running for longer than a background wake gives. So when Velix leaves the screen with update work
/// left, it asks iOS for a processing run, which iOS grants while the phone is idle (often overnight); the run
/// installs the pending updates to the end, under the same rules as in the foreground (Update automatically, Wi-Fi).
enum BackgroundUpdates {
    static let identifier = "io.github.over-map.velix.pack-update"

    /// At launch, before it ends (BGTaskScheduler's rule).
    @MainActor static func register(pack: @escaping @MainActor () -> PackService) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { run(task, pack: pack()) }
        }
    }

    /// Velix left the screen: ask for a run if there is update work left.
    @MainActor static func scheduleIfNeeded(_ pack: PackService) {
        guard pack.hasUpdateWork else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("[pack] background run not scheduled: %@", "\(error)") }
    }

    @MainActor private static func run(_ task: BGTask, pack: PackService) {
        NSLog("[pack] background run")
        let work = Task { @MainActor in
            await pack.runUpdates()
            let left = pack.hasUpdateWork
            if left { scheduleIfNeeded(pack) }
            NSLog("[pack] background run done%@", left ? ", more next time" : "")
            task.setTaskCompleted(success: !left)
        }
        task.expirationHandler = {
            // Time's up: stop cleanly (staged files and resume data stay), the work above then completes the task.
            MainActor.assumeIsolated { pack.pauseUpdates() }
            _ = work
        }
    }
}

/// UIKit hooks SwiftUI's App has no place for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// A background pack download finished while Velix wasn't running: iOS launches it in the background to deliver
    /// the session's events.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundPackDownloader.identifier else { return completionHandler() }
        BackgroundPackDownloader.shared.handleEvents(completionHandler)
    }

    /// Riding turns with the phone (backlog item 7, Filippo 8 Dec); every other screen is built for portrait only.
    @MainActor static private(set) var orientations: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }

    /// Lets the screen turn to landscape (the riding screen is up) or brings it back to portrait.
    @MainActor static func allowLandscape(_ on: Bool) {
        let mask: UIInterfaceOrientationMask = on ? .allButUpsideDown : .portrait
        guard mask != orientations else { return }
        orientations = mask
        // The riding screen keeps its panels clear of the notch, on whichever side it is (RidingScreen.notchLeading).
        if on { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
        else { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var vc = window.rootViewController
                while let v = vc { v.setNeedsUpdateOfSupportedInterfaceOrientations(); vc = v.presentedViewController }
            }
            if !on { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}
