import SwiftUI
import UsualMailKit

/// The mail being answered or passed on, folded to a line under the person's words: opened, it can be read while
/// writing. A reply says whether it goes along under the answer; a forward always takes it along.
struct AnsweredMail: View {
    @Bindable var model: ComposeModel
    /// Before it opens: the iPhone's keyboard makes room for it.
    let opens: () -> Void
    @Environment(MailStore.self) private var store
    @State private var open = false

    /// How tall the opened mail is at most, the rest scrolling.
    #if os(iOS)
        static let height: CGFloat = 220
    #else
        static let height: CGFloat = 260
    #endif

    var body: some View {
        if model.kind != .new {
            VStack(alignment: .leading, spacing: 8) {
                LineOrStack(spacing: 8) {
                    if let original = model.original {
                        Button {
                            #if os(iOS)
                                if !open { opens() }
                            #endif
                            withAnimation(Motion.move) { open.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Icon.expand.view(size: 14, tint: Theme.time)
                                    .rotationEffect(.degrees(open ? 0 : -90))
                                Text(verbatim: Self.line(original, kind: model.kind))
                                    .sans(ComposeType.note)
                                    .foregroundStyle(Theme.secondary)
                                    .lines(1)
                            }
                            .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(PlainControlStyle())
                        .accessibilityValue(open ? "Expanded" : "Collapsed")
                    }
                    LineSpacer(minLength: 8)
                    if model.kind == .reply {
                        Toggle(isOn: $model.quote) {
                            Text(verbatim: "Quote it")
                                .sans(ComposeType.note)
                                .foregroundStyle(Theme.secondary)
                        }
                        #if os(macOS)
                            .toggleStyle(.checkbox)
                        #else
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .fixedSize()
                            // It is drawn a little wider than it says, and the composer cuts what stands out.
                            .padding(.trailing, 2)
                        #endif
                        .help("Puts the mail you answer under your answer.")
                    }
                }
                if open, let original = model.original {
                    ScrollView {
                        MessageBody(message: original, client: store.apiClient)
                            .padding(12)
                    }
                    .frame(maxHeight: Self.height)
                    .background(Color.black.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
                    .transition(.blurReveal)
                }
            }
            .padding(.vertical, 8)
        }
    }

    /// "Maya Kim wrote: Can you look at the terms…", or of a forward "Goes along: Maya Kim, Can you look…".
    static func line(_ message: Message, kind: ComposeModel.Kind) -> String {
        let who = message.outgoing ? "You" : message.from.displayName
        let words = MailPage.firstWords(of: message)
        let said = words.isEmpty ? message.subject : words
        return kind == .forward ? "Goes along: \(who), \(said)" : "\(who) wrote: \(said)"
    }
}
