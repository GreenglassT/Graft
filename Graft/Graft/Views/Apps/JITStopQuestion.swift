import SwiftUI

/// "Stop waiting?", asked once, at window level, from `session.confirmingStop`
/// (release review B6): the sheet's Stop, the pane's session line and the
/// device page all call `JITStore.stop()`, which hides the sheet and sets it.
///
/// Optional, as `ContentView`'s store is (`AppUpdatesPresenter`'s reason):
/// nil only in a test that hosts the window for something else, and then
/// nothing is asked.
struct JITStopQuestion: ViewModifier {
    @ObservedOptionalObject var store: JITStore?

    func body(content: Content) -> some View {
        content.confirmationDialog(OpenWithJITSheet.stopTitle, isPresented: Binding(
            get: { store?.session?.confirmingStop == true },
            set: { if !$0 { store?.keepWaiting() } }
        )) {
            Button(OpenWithJITSheet.stopButton, role: .destructive) { store?.confirmStop() }
            Button(OpenWithJITSheet.keepWaiting, role: .cancel) { store?.keepWaiting() }
        } message: {
            Text(OpenWithJITSheet.stopBody(appName: store?.session?.appName ?? "the app"))
        }
    }
}
