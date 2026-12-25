import SwiftUI

extension View {
    /// A row's menu: a right click on the Mac, a hold on the iPhone.
    func rowContextMenu(@ViewBuilder _ menu: () -> some View) -> some View {
        #if os(iOS)
            HeldRow(row: self, menu: menu())
        #else
            contextMenu(menuItems: menu)
        #endif
    }
}

#if os(iOS)
    /// A row and its menu. While the menu is open the row lies lifted over the list, and higher up than it was where
    /// the menu needs the room: on a ground of its own, since rows have none and the words under it would show through.
    private struct HeldRow<Row: View, Menu: View>: View {
        let row: Row
        let menu: Menu
        @State private var width: CGFloat?

        var body: some View {
            row
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    width = $0
                }
                .contextMenu {
                    menu
                } preview: {
                    row.frame(width: width, alignment: .leading)
                        .padding(12)
                        .background(Color.white)
                }
        }
    }
#endif
