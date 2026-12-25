import SwiftUI
import UsualMailKit

/// One licence's full text, from Settings' About tab (`Acknowledgements`): its name, whose it is, the text as written
/// (monospaced and selectable, a paragraph at a time, so a long licence lays out as it scrolls), a page about it when
/// there is one, and Done. A sheet on the Mac and the iPhone; everything in it comes from the app's bundles, offline.
struct LicenceSheet: View {
    let entry: Acknowledgement
    let done: () -> Void

    /// The text's size: small enough that the licences' 80 columns fit the Mac's sheet.
    static let textSize: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepTitle(entry.name)
            StepText(entry.about, size: 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(entry.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(verbatim: paragraph)
                            .systemFace(Self.textSize, design: .monospaced)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                if let page = entry.page {
                    WebLink(title: page.title, destination: page.url)
                }
                Spacer(minLength: 12)
                Button(action: done) {
                    LightButtonLabel(title: "Done")
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        #if os(macOS)
            .sheetWidth(600, widest: .infinity)
            .sheetHeight(640)
        #else
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #endif
    }
}
