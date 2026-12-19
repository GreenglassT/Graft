// The Apple TV stub's only source. Graft never installs or runs this app: it
// builds it so Xcode makes a provisioning profile, then reads the profile out.
import SwiftUI

@main
struct StubApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Graft")
        }
    }
}
