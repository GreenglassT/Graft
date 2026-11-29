import SwiftUI

/// Settings › Jailbreak: the switch that puts the Decrypt card on every
/// device's page (spec 2.4 §3.1). Off by default. With it off, the card still
/// shows for a device that looks jailbroken, with an offer to turn this on.
struct JailbreakDumpingSection: View {
    @AppStorage(DumpSetting.key) private var on = false

    /// The section's own title: what anything pointing here names
    /// ("Settings › Jailbreak").
    static let sectionTitle = "Jailbreak"
    static let title = "Dump apps from a jailbroken device"
    /// Says what the check that runs with the switch off costs: an SSH banner
    /// read, with no login (`--jailbreak-probe`).
    static let note = "Shows the Decrypt card on a device's page. It also appears on its own for a "
        + "device that looks jailbroken: Graft checks whether an SSH server answers on it when it "
        + "connects and when you open its page, with no login."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: Self.sectionTitle)
            VStack(alignment: .leading, spacing: Metrics.rowGap) {
                Toggle(Self.title, isOn: $on)
                    .font(AppFont.body)
                Text(Self.note)
                    .font(AppFont.body)
                    .foregroundStyle(Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Metrics.cardPadding).padding(.vertical, Metrics.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }
}
