import SwiftUI
import UsualMailKit

/// A rule made or changed (`RuleForm`): whose mail it is for, with how much of it is here already, and what always
/// happens to that mail. Over the buttons, always in sight, the rule as the sentence it will be known by, and whether
/// saving it sorts the mail already here too. Save keeps it and closes; Cancel or Esc leaves everything as it was.
struct RuleSheet: View {
    /// With the form once the server kept the rule, with nothing when the sheet is left or the rule is gone.
    let done: (RuleForm?) -> Void
    @State private var form: RuleForm
    @State private var isAsking = false
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window

    init(_ form: RuleForm, done: @escaping (RuleForm?) -> Void) {
        self.done = done
        _form = State(initialValue: form)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(RuleSheetWords.title(form.rule))
                .padding([.horizontal, .top], 24)
            Group {
                #if os(macOS)
                    // As tall as what it holds, until the window is shorter.
                    FittedLayout(cap: .infinity, floor: 160) { choices }
                #else
                    choices
                #endif
            }
            .mask { Self.fadingAtTheFoot }
            VStack(alignment: .leading, spacing: 12) {
                words
                present
                buttons
            }
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 4)
        }
        .animation(Motion.move, value: form.choices)
        .animation(Motion.move, value: form.present)
        .animation(Motion.reveal, value: form.sortsPresent)
        .animation(Motion.move, value: form.asksTasks)
        .animation(Motion.reveal, value: form.sentence)
        .animation(Motion.reveal, value: form.refusal)
        #if os(macOS)
            .frame(width: 420)
        #endif
        .frame(maxHeight: AddMailboxSheet.maxHeight(window: window))
        .task { await form.look(in: store) }
        .task(id: form.match) {
            // While the subject's words are typed, once they rest.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await form.count(in: store)
        }
    }

    /// What scrolls on under the words fades out above them. The last row has the form's own margin under it.
    private static var fadingAtTheFoot: some View {
        VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: FittedScrollMetrics.fade)
        }
    }

    // MARK: What it holds

    private var choices: some View {
        SettingsView.page {
            SettingsView.group(RuleSheetWords.whose) {
                ForEach(form.choices, id: \.self) { choice in
                    ChosenSender(
                        words: RuleSheetWords.who(choice, name: form.name), count: form.count(of: choice),
                        chosen: form.whose == choice
                    ) { form.whose = choice }
                }
                HStack(spacing: 12) {
                    Text(verbatim: RuleSheetWords.subject)
                        .foregroundStyle(Theme.ink)
                        .accessibilityHidden(true)
                    TextField(RuleSheetWords.subject, text: $form.subject, prompt: Text(RuleSheetWords.anySubject))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        // Mail is matched by the words as they are typed.
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                }
            }
            SettingsView.group(RuleSheetWords.what, footer: [RuleSheetWords.when(form)]) {
                picker(
                    "Sort as", $form.category, RuleSheetWords.categories(with: form.category),
                    RuleSheetWords.category)
                picker("Goes to", $form.place, RuleForm.Place.allCases, RuleSheetWords.place)
                if store.hasTasks, form.asksTasks {
                    picker("Add to Tasks", $form.task, RuleForm.TaskChoice.allCases, RuleSheetWords.task)
                }
                Toggle("Mark as read", isOn: $form.marksRead)
                    .toggleStyle(.switch)
                    .foregroundStyle(Theme.ink)
            }
            if let present = form.present {
                SettingsView.group(RuleSheetWords.newest) {
                    ForEach(present.newest) { PresentMail(mail: $0) }
                }
            }
            if let rule = form.rule {
                SettingsView.group(nil) {
                    SettingsView.action(RuleSheetWords.remove(rule), destructive: true) { isAsking = true }
                        .question(RuleSheetWords.question(rule), isPresented: $isAsking) {
                            Task { if await form.remove(in: store) { done(nil) } }
                        }
                }
            }
        }
    }

    private func picker<Choice: Hashable>(
        _ title: String, _ chosen: Binding<Choice>, _ choices: [Choice], _ words: @escaping (Choice) -> String
    ) -> some View {
        Picker(title, selection: chosen) {
            ForEach(choices, id: \.self) { Text(verbatim: words($0)).tag($0) }
        }
        .pickerStyle(.menu)
        .foregroundStyle(Theme.ink)
        .tint(Theme.secondary)
    }

    @ViewBuilder private var words: some View {
        Text(verbatim: form.sentence ?? RuleSheetWords.nothing)
            .font(Theme.sans(SettingsType.body))
            .foregroundStyle(form.sentence == nil ? Theme.secondary : Theme.ink)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
        if let other = form.replaces(in: store) {
            SettingsView.note(RuleSheetWords.replaces(other, by: form))
                .transition(.blurReveal)
        }
        if let refusal = form.refusal {
            SettingsView.refusal(refusal)
                .transition(.blurReveal)
        }
    }

    /// Whether saving it sorts the mail already here too.
    @ViewBuilder private var present: some View {
        if let present = form.present {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $form.sortsPresent) {
                    Text(verbatim: RuleSheetWords.present(present.threads, place: form.place))
                        .font(Theme.sans(SettingsType.body))
                        .foregroundStyle(Theme.ink)
                        .contentTransition(.numericText())
                }
                .pointer()
                if form.sortsPresent {
                    SettingsView.note(RuleSheetWords.left(form))
                        .transition(.blurReveal)
                }
            }
            .transition(.blurReveal)
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            Button {
                done(nil)
            } label: {
                LightButtonLabel(title: "Cancel")
            }
            .buttonStyle(PlainControlStyle())
            .keyboardShortcut(.cancelAction)
            Button {
                Task { if await form.save(in: store) { done(form) } }
            } label: {
                DarkButtonLabel(
                    title: form.isSaving ? RuleSheetWords.saving(form) : RuleSheetWords.save(form),
                    busy: form.isSaving, enabled: form.canSave)
            }
            .buttonStyle(PlainControlStyle())
            .disabled(form.isSaving || !form.canSave)
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// Whose mail the rule can be for: one of a few, and how much of theirs is here.
private struct ChosenSender: View {
    let words: (title: String, detail: String?)
    let count: Int?
    let chosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                ChoiceMark(selected: chosen)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: words.title)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(3)
                    if let detail = words.detail {
                        Text(verbatim: detail)
                            .font(Theme.sans(SettingsType.note))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                if let count {
                    Text(verbatim: RuleSheetWords.count(count))
                        .font(Theme.sans(SettingsType.note))
                        .foregroundStyle(Theme.time)
                        .contentTransition(.numericText())
                        .transition(.blurReveal)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .animation(Motion.reveal, value: chosen)
        .animation(Motion.reveal, value: count)
    }
}

/// One of the newest mails the rule would sort, to see that it is the right mail.
private struct PresentMail: View {
    let mail: MailThread

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: RuleSheetWords.line(mail))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: CalendarDay(mail.lastMessageAt, in: .current).dayMonth)
                .foregroundStyle(Theme.time)
                .fixedSize()
        }
        .font(Theme.sans(SettingsType.note))
        .accessibilityElement(children: .combine)
    }
}
