import Foundation
import Network
import HYSCore
import HYSFirebase
import HYSTools

/// Is there a usable network path (the router never sends text without one).
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()
    private let monitor = NWPathMonitor()
    private let flag = SharedFlag(true)

    private init() {
        monitor.pathUpdateHandler = { [flag] p in flag.value = p.status == .satisfied }
        monitor.start(queue: DispatchQueue(label: "hys.network"))
    }

    var isOnline: Bool { flag.value }
}

/// Launch options (UserDefaults argument domain, e.g. `-HYSAutoStart YES`, or environment variables passed to the
/// simulator as `SIMCTL_CHILD_…`).
struct LaunchOptions {
    var bridgeURL: URL
    var inputMode: InputMode
    var autoStart: Bool
    /// "confirm" or "settings": open that sheet at launch (screenshots).
    var sheet: String?
    /// Development: confirm every heard line, and run contractor A → contractor B → comparison by itself.
    var autoConfirm: Bool
    var eveningDemo: Bool
    /// Development: on the comparison, scroll to the questions after a moment (screenshots).
    var compareTour: Bool
    /// Development: log each sentence's bubbles; at the end of a walkthrough write its counters to Firestore with and
    /// without the App Check header (the second must be refused while App Check is enforced).
    var logOutcomes: Bool
    var firestoreCheck: Bool
    /// Development: evening tour (confirm list and settings shown after the first walkthrough) and the cloud price
    /// check setting for the second contractor (`-HYSCheckPricesInCloudB YES|NO`).
    var eveningTour: Bool
    var secondContractorChecksPrices: Bool?

    init(defaults: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment) {
        let url = env["HYS_BRIDGE_URL"] ?? defaults.string(forKey: "HYSBridgeURL")
        bridgeURL = url.flatMap(URL.init(string:)) ?? BridgeClient.defaultURL
        #if targetEnvironment(simulator)
        let fallback = InputMode.bridge
        #else
        let fallback = InputMode.mic
        #endif
        inputMode = (env["HYS_INPUT"] ?? defaults.string(forKey: "HYSInput")).flatMap(InputMode.init(rawValue:)) ?? fallback
        autoStart = env["HYS_AUTOSTART"] == "1" || defaults.bool(forKey: "HYSAutoStart")
        sheet = env["HYS_SHEET"] ?? defaults.string(forKey: "HYSSheet")
        autoConfirm = env["HYS_AUTOCONFIRM"] == "1" || defaults.bool(forKey: "HYSAutoConfirm")
        eveningDemo = env["HYS_EVENING_DEMO"] == "1" || defaults.bool(forKey: "HYSEveningDemo")
        compareTour = defaults.bool(forKey: "HYSCompareTour")
        logOutcomes = defaults.bool(forKey: "HYSLogOutcomes")
        eveningTour = defaults.bool(forKey: "HYSEveningTour")
        secondContractorChecksPrices = defaults.object(forKey: "HYSCheckPricesInCloudB") == nil ? nil : defaults.bool(forKey: "HYSCheckPricesInCloudB")
        firestoreCheck = defaults.bool(forKey: "HYSFirestoreCheck")
    }
}

@MainActor
enum AppBoot {
    static var isUnitTest: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil || env["XCTestSessionIdentifier"] != nil
    }

    /// The models without Firebase (no GoogleService-Info.plist in the bundle): Apple Foundation Models only.
    static func localModels() -> SentenceModels {
        SentenceModels(hybrid: SystemModelBackend(), localOnly: SystemModelBackend(), cloud: nil)
    }

    static func firebaseModels(_ config: HYSConfig) -> SentenceModels {
        let m = firebaseSentenceModels(config: config)
        return SentenceModels(hybrid: m.hybrid, localOnly: m.localOnly, cloud: m.cloud)
    }

    static func makeModel(options: LaunchOptions = LaunchOptions()) -> WalkthroughModel {
        let hasPlist = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil
        let useFirebase = hasPlist && !isUnitTest
        if useFirebase {
            #if DEBUG
            configureFirebase(appCheckDebug: true)
            #else
            configureFirebase(appCheckDebug: false)
            #endif
        }
        let config = HYSConfig.default
        let monitor = NetworkMonitor.shared
        let model = WalkthroughModel(config: config, models: useFirebase ? firebaseModels(config) : localModels(), ledger: CallLedger(),
                                     online: { monitor.isOnline }, defaults: .standard)
        model.firebaseConfigured = useFirebase
        model.bridgeURL = options.bridgeURL
        model.inputMode = options.inputMode
        model.autoConfirm = options.autoConfirm
        model.eveningDemo = options.eveningDemo
        model.logOutcomes = options.logOutcomes
        model.eveningTour = options.eveningTour
        model.secondContractorChecksPrices = options.secondContractorChecksPrices
        if useFirebase && options.firestoreCheck {
            model.runLogger = { meta in
                let with = await FirestoreRunLog.write(meta)
                let without = await FirestoreRunLog.write(meta, withAppCheck: false)
                AppLog.line("HYS-FIRESTORE", ["with_app_check": "\(with.status)", "with_detail": with.detail,
                                              "without_app_check": "\(without.status)", "without_detail": without.detail])
            }
        }
        if useFirebase { model.pairing = CountingPairing(inner: FirebasePairingModel(modelName: config.compareModel), ledger: model.ledger) }
        AppLog.line("HYS-BOOT", ["firebase": useFirebase ? "configured" : "absent", "input": options.inputMode.rawValue,
                                 "check_prices_in_cloud": model.checkPricesInCloud ? "on" : "off"])
        if useFirebase {
            Task {
                do {
                    _ = try await signInAnonymously()
                    AppLog.line("HYS-AUTH", ["anonymous": "signed in"])
                } catch {
                    AppLog.line("HYS-AUTH", ["error": error.localizedDescription])
                }
                let (c, problems) = await fetchConfig()
                model.apply(config: c, models: firebaseModels(c), problems: problems)
                model.pairing = CountingPairing(inner: FirebasePairingModel(modelName: c.compareModel), ledger: model.ledger)
                AppLog.line("HYS-CONFIG", ["parse_mode": c.parseMode.rawValue, "cloud_enabled": "\(c.cloudEnabled)",
                                           "cloud_check_every_price": "\(c.cloudCheckEveryPrice)", "problems": problems.joined(separator: ",")])
            }
        }
        if options.autoStart && !isUnitTest { model.startListening() }
        return model
    }
}
