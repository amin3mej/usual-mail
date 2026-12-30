import SwiftUI
import UsualMailKit

/// One of the lines a mail is addressed on: To, Cc or Bcc, the people on it as chips, and a field after them. A comma,
/// Return, a space after a whole address or leaving the field makes a chip of what is typed; what isn't an address
/// stays as typed. People from the mail the server holds are suggested under it: Return or Tab takes the marked one, the
/// arrows mark another, and an address typed whole goes in as it is (`marked`). Backspace in the empty field takes the
/// last chip off.
struct PeopleField: View {
    let field: ComposeModel.Field
    let model: ComposeModel
    @FocusState.Binding var focus: ComposeFocus?
    /// Adds the others the answered mail went to, from the end of the To line. Nil when nobody is left out.
    var answerEveryone: (() -> Void)? = nil
    /// Shows Cc and Bcc, after it. Nil once they show.
    var showCopies: (() -> Void)? = nil
    /// Whom the arrows are on, by address. Nil until they are used.
    @State private var picked: String?
    /// How tall the people on the line are.
    @State private var tall: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.stacksLines) private var stacks
    @Grown private var chip = ComposeType.chip
    @Grown private var label = ComposeRowMeasures.label
    /// The room what is typed gets on a line.
    @Grown private var typing: CGFloat = 120

    /// How tall the line gets before it scrolls: three lines of people, two at the accessibility sizes.
    private var tallest: CGFloat {
        let lines: CGFloat = textSize.isAccessibilitySize ? 2 : 3
        return lines * chip + (lines - 1) * FlowLayout.lineSpacing
    }

    /// The most suggestions shown at once. On the iPhone they end above the keyboard.
    #if os(iOS)
        private var most: Int { textSize.isAccessibilitySize ? 2 : 4 }
    #else
        private var most: Int { textSize.isAccessibilitySize ? 4 : 8 }
    #endif

    private var typed: String { model.typed[field] ?? "" }
    private var suggested: [Person] { Array(model.suggestions.prefix(most)) }
    private var suggests: Bool { focus == .people(field) && !model.suggestions.isEmpty }
    private var marked: Int? { Self.marked(suggested, typed: typed, picked: picked) }

    /// Which of the people shown Return or Tab takes: the one the arrows are on; for an address typed whole the person
    /// who has it, and nobody whose address only begins so; else the first. Nil: what is typed is taken itself.
    static func marked(_ people: [Person], typed: String, picked: String?) -> Int? {
        if let picked, let index = people.firstIndex(where: { $0.email == picked }) { return index }
        guard let whole = Address.parseList(typed).addresses.first,
            // No domain ends in one letter: more is to come.
            whole.email.split(separator: ".").last.map({ $0.count > 1 }) == true
        else { return people.isEmpty ? nil : 0 }
        // With a name of its own it says all there is to say.
        return whole.name == nil ? people.firstIndex { $0.email.lowercased() == whole.email } : nil
    }

    static func title(_ field: ComposeModel.Field) -> String {
        switch field {
        case .to: "To"
        case .cc: "Cc"
        case .bcc: "Bcc"
        }
    }

    var body: some View {
        ComposeRow(title: Self.title(field)) {
            ScrollView {
                // The empty field stays beside the last of them; what is typed gets room.
                FlowLayout(fillsLast: true, leastLast: typed.isEmpty ? 24 : typing) {
                    ForEach(model.people(in: field), id: \.email) { person in
                        PersonChip(person: person, showsAddress: model.showsAddress(of: person)) {
                            model.remove(person, from: field)
                        }
                    }
                    input
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    tall = $0
                }
            }
            .frame(height: min(max(tall, chip), tallest))
            .scrollBounceBehavior(.basedOnSize)
            // The field, after the last of them, stays in sight.
            .defaultScrollAnchor(.bottom)
            if let answerEveryone { LineEnd(title: Answer.replyAll.title, action: answerEveryone) }
            if let showCopies {
                LineEnd(title: "Cc Bcc", action: showCopies).accessibilityLabel("Show Cc and Bcc")
            }
        }
        // Anywhere on the line writes in it.
        .contentShape(Rectangle())
        .onTapGesture { focus = .people(field) }
        .hanging(leading: stacks ? 0 : label) {
            if suggests {
                SuggestionList(people: suggested, marked: marked) { take($0) }
                    .transition(.opacity)
            }
        }
        .zIndex(suggests ? 1 : 0)
        .animation(Motion.leave, value: suggests)
    }

    private var input: some View {
        TextField(
            Self.title(field), text: Binding(get: { typed }, set: { change(to: $0) }),
            prompt: Text(verbatim: "")
        )
        .labelsHidden()
        .textFieldStyle(.plain)
        .sans(ComposeType.field)
        .foregroundStyle(Theme.ink)
        .autocorrectionDisabled()
        .frame(height: chip)
        .focused($focus, equals: .people(field))
        .onSubmit { submit() }
        #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .textContentType(.emailAddress)
            .submitLabel(.next)
        #endif
        .onKeyPress(.downArrow) { move(by: 1) }
        .onKeyPress(.upArrow) { move(by: -1) }
        .onKeyPress(.tab) {
            // Then on to the next field, as Tab does; leaving this one takes what is typed.
            takeMarked()
            return .ignored
        }
        .onKeyPress(.delete) {
            guard typed.isEmpty, let last = model.people(in: field).last else { return .ignored }
            model.remove(last, from: field)
            return .handled
        }
        .accessibilityLabel(Self.title(field))
    }

    private func change(to text: String) {
        // The field says its text once more as Return is pressed.
        guard text != typed else { return }
        model.typed[field] = text.isEmpty ? nil : text
        picked = nil
        if Self.ends(text) {
            model.takeTyped(in: field)
            model.clearSuggestions()
        } else {
            model.suggest(for: text)
        }
    }

    /// Whether what is typed is done with: a separator is in it, or a space follows a whole address.
    static func ends(_ text: String) -> Bool {
        if text.contains(where: { ",;".contains($0) || $0.isNewline }) { return true }
        guard text.hasSuffix(" ") else { return false }
        let read = Address.parseList(text)
        return !read.addresses.isEmpty && read.invalid.isEmpty
    }

    private func submit() {
        if takeMarked() { return }
        if typed.isEmpty {
            focus = .subject
        } else {
            if model.takeTyped(in: field) { model.clearSuggestions() }
            // Return leaves a field; the next person goes in the same one.
            focus = .people(field)
        }
    }

    /// Takes the marked person. False when nobody is.
    @discardableResult
    private func takeMarked() -> Bool {
        guard suggests, let marked else { return false }
        take(suggested[marked])
        return true
    }

    private func take(_ person: Person) {
        picked = nil
        model.add(person.address, to: field)
        model.clearSuggestions()
        focus = .people(field)
    }

    private func move(by step: Int) -> KeyPress.Result {
        guard suggests else { return .ignored }
        let from = marked ?? (step > 0 ? -1 : suggested.count)
        picked = suggested[min(max(from + step, 0), suggested.count - 1)].email
        return .handled
    }
}

/// A quiet button at the end of the To line: "Reply all", "Cc Bcc".
private struct LineEnd: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .sans(ComposeType.field)
                .foregroundStyle(Theme.time)
                .fixedSize()
                .grownFrame(height: ComposeType.chip)
                .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PlainControlStyle())
        .barTextSize()
        .padding(.leading, 12)
    }
}

extension View {
    /// Shows `content` under this view, over whatever follows it: its top at this view's foot, so what is typed here
    /// stays in sight.
    func hanging(leading: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        overlay(alignment: .bottomLeading) {
            ZStack(alignment: .topLeading) { content() }
                .padding(.leading, leading)
                // On the stack: SwiftUI ignores a guide set inside an `if`.
                .alignmentGuide(.bottom) { $0[.top] - 2 }
        }
    }
}

/// Everyone a mail goes to on one line: while its words are written on the iPhone, whose keyboard leaves no room for
/// more, and in a reply session. A press opens the lines.
struct FoldedPeople: View {
    let model: ComposeModel
    var answerEveryone: (() -> Void)? = nil
    let open: () -> Void

    var body: some View {
        ComposeRow(title: PeopleField.title(.to)) {
            Button(action: open) {
                Text(
                    verbatim: Self.words(
                        to: model.to, cc: model.cc, bcc: model.bcc, showsAddress: model.showsAddress(of:))
                )
                .sans(ComposeType.field)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .grownFrame(minHeight: ComposeType.chip, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainControlStyle())
            .accessibilityHint("Shows everyone it goes to.")
            if let answerEveryone { LineEnd(title: Answer.replyAll.title, action: answerEveryone) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }

    /// "Lotte Brandt, Quay Properties, Cc Dana Whitfield", with the address of whoever `showsAddress` says:
    /// "Lotte Brandt (studio@elsewhere.example)".
    static func words(
        to: [Address], cc: [Address], bcc: [Address], showsAddress: (Address) -> Bool = { _ in false }
    ) -> String {
        let named = [(to, ""), (cc, "Cc "), (bcc, "Bcc ")].compactMap { people, before in
            people.isEmpty
                ? nil
                : before
                    + people.map {
                        showsAddress($0) && $0.displayName != $0.email
                            ? "\($0.displayName) (\($0.email))" : $0.displayName
                    }.joined(separator: ", ")
        }
        return named.joined(separator: ", ")
    }
}

/// A line of the composer's top: its name in a column of its own, then what it holds, with a hairline under it. Never
/// less tall than what it holds, however little room there is. Where the text is too large for the line
/// (`stacksLines`), the name takes no more than its own width.
struct ComposeRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.stacksLines) private var stacks
    @Grown private var label = ComposeRowMeasures.label
    @Grown private var chip = ComposeType.chip

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(verbatim: title)
                .sans(ComposeType.field)
                .foregroundStyle(Theme.time)
                .fixedSize()
                .frame(width: stacks ? nil : label, height: chip, alignment: .leading)
                .padding(.trailing, stacks && !title.isEmpty ? 12 : 0)
                .accessibilityHidden(true)
            content
        }
        .padding(.vertical, (ComposeType.row - ComposeType.chip) / 2)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.cardRule).frame(height: 1) }
    }
}

enum ComposeRowMeasures {
    #if os(iOS)
        static let label: CGFloat = 58
    #else
        static let label: CGFloat = 52
    #endif
}

/// Someone a mail goes to: their name, or their address without one, and an x that takes them off. With `showsAddress`
/// the address too (`ComposeModel.showsAddress`).
private struct PersonChip: View {
    let person: Address
    let showsAddress: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: person.displayName)
                .sans(ComposeType.field)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsAddress, person.displayName != person.email {
                Text(verbatim: person.email)
                    .sans(ComposeType.field)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // The name gives way: the address is what tells.
                    .layoutPriority(1)
            }
            Button(action: remove) {
                Icon.close.view(size: 10, tint: Theme.secondary)
                    .contentShape(Rectangle().inset(by: -8))
                    // As far as the next person.
                    .touchRoom(atMost: 14)
            }
            .buttonStyle(PlainControlStyle())
            .accessibilityLabel("Remove \(person.displayName)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .grownFrame(height: ComposeType.chip)
        .paper(in: Capsule())
        .help(person.email)
        .contextMenu {
            Button("Copy Address", systemImage: "doc.on.doc") { Pasteboard.copy(person.email) }
            Button("Remove", systemImage: "xmark", role: .destructive, action: remove)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The people suggested for what is typed, under the field.
private struct SuggestionList: View {
    let people: [Person]
    /// The one Return takes.
    let marked: Int?
    let take: (Person) -> Void
    @Environment(\.stacksLines) private var stacks

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                Button {
                    take(person)
                } label: {
                    HStack(spacing: 8) {
                        Avatar(name: person.address.displayName, key: person.email)
                        name(of: person)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .grownFrame(height: ComposeType.row)
                    .background(Color.black.opacity(index == marked ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityAddTraits(index == marked ? .isSelected : [])
            }
        }
        .padding(4)
        .grownFrame(maxWidth: 440)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }

    /// Their name with the address beside it, or under it on the iPhone and where the text is too large for both on a
    /// line.
    private func name(of person: Person) -> some View {
        let under = !Pointer.exists || stacks
        let layout =
            under
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        let note = under ? ComposeType.note : ComposeType.field
        return layout {
            Text(verbatim: person.address.displayName)
                .sans(ComposeType.field)
                .foregroundStyle(Theme.ink)
            if person.address.displayName != person.email {
                Text(verbatim: person.email)
                    .sans(note)
                    .foregroundStyle(Theme.secondary)
                    .truncationMode(.middle)
            }
        }
        .lineLimit(1)
    }
}
