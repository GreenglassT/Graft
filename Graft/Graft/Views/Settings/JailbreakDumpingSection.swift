import SwiftUI

/// Settings › Other's Jailbreak dumping row: the switch that puts the Dump
/// card on every device's page (spec 2.4 §3.1). Off by default. With it off,
/// the card still shows for a device that appears to be jailbroken, with an
/// offer to turn this on.
struct JailbreakDumpingSection: View {
    @AppStorage(DumpSetting.key) private var on = false

    /// The row's name: what anything pointing here names ("Settings ›
    /// Jailbreak dumping").
    static let sectionTitle = "Jailbreak dumping"
    static let title = "Dump apps from a jailbroken device"
    /// Says what the check that runs with the switch off costs: an SSH banner
    /// read, with no login (`--jailbreak-probe`).
    static let note = "Adds Dump an app to device pages. Graft also checks each device for an SSH server, "
        + "without logging in."

    var body: some View {
        settingRow(Self.sectionTitle) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(Self.title, isOn: $on)
                    .controlFill()
                    .font(AppFont.body)
                Text(Self.note)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
