#if os(iOS)
import UIKit

extension PhoneAppDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        PhoneRelay.shared.registered(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PhoneRelay.shared.registered(nil)
    }

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard RelayWake(userInfo) == .refresh else { return .noData }
        return await PhoneRelay.shared.refresh()
    }
}
#endif
