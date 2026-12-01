import Foundation
import NetworkExtension
import UserNotifications

/// The Local Push extension: iOS runs it while the iPhone is on one of the
/// Wi-Fi networks the app listed, whether the phone is locked or the app is
/// closed. It holds the authenticated event stream to the paired Mac open and
/// turns each event into a local notification, which iOS mirrors to the watch.
///
/// It is one more client of the same pairing: the token comes from the shared
/// Keychain, the pairing from the App Group, and the Mac sees it as a second
/// stream from the same device (`X-Uncoil-Client: pushProvider`), which is how
/// the Mac's status knows background delivery is on. Events the app already
/// showed are skipped through the shared event log, and the other way round.
final class PushProvider: NEAppPushProvider {
    @MainActor private var link: CompanionLink?

    override func start() {
        let configuration = providerConfiguration
        Task { @MainActor in
            // The app keeps the pairing current in the App Group; the
            // configuration is only a fallback for a first start without it.
            if PairingStore.load() == nil, let mac = PushConfiguration.pairedMac(from: configuration) {
                PairingStore.save(mac)
            }
            let link = CompanionLink(
                clientKind: CompanionWire.clientPushProvider,
                storage: .appGroup,
                discovery: .bonjour(),
                monitor: NetworkPathMonitor()
            )
            link.presence = {
                CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .pushProvider)
            }
            link.onEvent = { event in EventNotifier.deliver(event) }
            self.link = link
            link.start()
        }
    }

    override func stop(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            self.link?.stop()
            self.link = nil
            completionHandler()
        }
    }

    /// Called about once a minute while the extension runs: a waiting link
    /// tries again now rather than at the end of its backoff.
    override func handleTimerEvent() {
        Task { @MainActor in self.link?.wake() }
    }
}
