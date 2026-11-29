import Foundation

/// Settings › Jailbreak's "Dump apps from a jailbroken device" (spec 2.4 §3.1): off by
/// default. The device page shows the Decrypt card when it's on, or when the
/// device looks jailbroken (`DeviceAppsStore.sightings`).
///
/// The views read it through `@AppStorage(DumpSetting.key)`, whose store a
/// test replaces with `.defaultAppStorage(_:)`. `defaults` is required here,
/// never `.standard` by default, for the reason `NoRealDefaultsTests` gives.
enum DumpSetting {
    static let key = "dump.fromJailbrokenDevices"
    static func isOn(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: key) }
    static func set(_ on: Bool, _ defaults: UserDefaults) { defaults.set(on, forKey: key) }
}
