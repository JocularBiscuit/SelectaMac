import Foundation
@testable import SelectaMac

/// Settings store for tests. The test bundle runs inside the app
/// (TEST_HOST), so `UserDefaults.standard` here IS the user's real settings
/// domain: tests must never write to it. This throwaway suite is reset on
/// every call.
enum TestDefaults {
    static let suiteName = "de.wollschlaeger.selectamac.unit-tests"

    static func make(writeSidecars: Bool = false, includeExtension: Bool = false) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(writeSidecars, forKey: SettingsKeys.writeSidecarsToCard)
        defaults.set(includeExtension, forKey: SettingsKeys.sidecarIncludesExtension)
        return defaults
    }
}
