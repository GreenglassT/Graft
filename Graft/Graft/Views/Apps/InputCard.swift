import SwiftUI

extension View {
    /// One of the page's input cards (D§6.1 set 2), the IPA card or the
    /// Tweaks card under it: padded, the column's full width and as tall as
    /// what it holds, on the card background.
    func inputCard() -> some View {
        padding(Metrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .cardStyle()
    }

    /// An input card that takes a dropped file on all of it, its padding
    /// included (the IPA card: D§6.1 item 2, "the whole section accepts a
    /// dropped IPA"). The drop goes on the card, not on its content, which
    /// is only as wide as what it holds. Tinted while a file is over it.
    func droppableInputCard(
        isTargeted: Binding<Bool>, perform: @escaping ([NSItemProvider]) -> Bool
    ) -> some View {
        inputCard()
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radius)
                    .fill(isTargeted.wrappedValue ? Palette.accent.opacity(0.08) : Color.clear)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metrics.radius))
            .onDrop(of: [.fileURL], isTargeted: isTargeted, perform: perform)
    }
}
