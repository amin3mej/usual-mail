import SwiftUI
import UsualMailKit

/// What an inbox alerts for and when, opened from its row in Settings' Alerts tab. Save keeps what changed and closes;
/// Cancel or Esc leaves everything as it was.
struct AlertsSheet: View {
    let inbox: Inbox
    let done: () -> Void
    @State private var form: AlertsForm
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window

    init(inbox: Inbox, done: @escaping () -> Void) {
        self.inbox = inbox
        self.done = done
        _form = State(initialValue: AlertsForm(inbox: inbox))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle("Alerts from \(inbox.name)")
                .padding([.horizontal, .top], 24)
            choices
            if let refusal = form.refusal {
                SettingsView.refusal(refusal)
                    .padding(.horizontal, 24)
                    .transition(.blurReveal)
            }
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button(action: done) {
                    LightButtonLabel(title: "Cancel")
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    DarkButtonLabel(title: form.isSaving ? "Saving…" : "Save", busy: form.isSaving, enabled: true)
                }
                .buttonStyle(PlainControlStyle())
                .disabled(form.isSaving)
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 12)
        }
        .animation(Motion.reveal, value: form.refusal)
        .animation(Motion.move, value: form.setsHours)
        .animation(Motion.move, value: form.hoursMatter)
        #if os(macOS)
            .sheetWidth(420)
        #endif
        .frame(maxHeight: AddMailboxSheet.maxHeight(window: window))
    }

    private var choices: some View {
        SettingsView.page {
            SettingsView.group(nil) {
                choice("People", "Mail someone you let in wrote", $form.people)
                choice("Codes", "Sign-in codes and links, at any time", $form.codes)
                choice("New senders", "The first mail from someone who waits in Screening", $form.newSenders)
            }
            if form.hoursMatter {
                SettingsView.group(nil, footer: form.setsHours ? [Self.outside] : []) {
                    Toggle("Only at set times", isOn: $form.setsHours)
                        .rowSwitch()
                        .foregroundStyle(Theme.ink)
                    if form.setsHours {
                        AlertDays(form: form)
                        time("From", $form.from)
                        time("To", $form.to)
                        if let elsewhere = AlertWords.elsewhere(form.timeZone) {
                            LineOrStack {
                                SettingsView.words("These are times in \(elsewhere).")
                                LineSpacer(minLength: 12)
                                SettingsView.link("Use my time zone") {
                                    form.timeZone = TimeZone.current.identifier
                                }
                            }
                        }
                    }
                }
            }
        }
        #if os(macOS)
            // As tall as what it holds, until the window is shorter.
            .fixedSize(horizontal: false, vertical: window.height > 640)
        #endif
    }

    static let outside =
        "At other times codes still alert, and so do senders you set to always. Mail that comes then waits in Home."

    private func choice(_ title: String, _ words: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(verbatim: title)
                .foregroundStyle(Theme.ink)
            Text(verbatim: words)
                .sans(SettingsType.note)
                .foregroundStyle(Theme.secondary)
        }
        .rowSwitch()
    }

    /// A time of day, whatever the day: minutes since midnight, on the clock of a day without a change of the hour.
    private func time(_ title: String, _ minutes: Binding<Int>) -> some View {
        HStack {
            // Beside the picker and not its label, which the Mac sets higher than the time.
            Text(verbatim: title)
                .foregroundStyle(Theme.ink)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            let date = Binding(
                get: { Date(timeIntervalSinceReferenceDate: Double(minutes.wrappedValue) * 60) },
                set: { minutes.wrappedValue = Self.minutes(at: $0) })
            #if os(macOS)
                DateField(title: title, date: date)
            #else
                DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
                    .labelsHidden()
            #endif
        }
        .environment(\.timeZone, .gmt)
    }

    /// Stepped down past midnight, the Mac's field goes to the day before.
    static func minutes(at date: Date) -> Int {
        let (day, minutes) = (24 * 60, Int((date.timeIntervalSinceReferenceDate / 60).rounded(.down)))
        return (minutes % day + day) % day
    }

    private func save() {
        Task {
            if await form.save(in: store) { done() }
        }
    }
}

/// The days of the week, each on or off.
private struct AlertDays: View {
    let form: AlertsForm

    #if os(iOS)
        private static let height: CGFloat = 36
    #else
        private static let height: CGFloat = 26
    #endif

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let chosen = form.days.contains(day)
                Button {
                    form.toggle(day: day)
                } label: {
                    Text(verbatim: String(AlertWords.day(day).prefix(1)))
                        .sans(SettingsType.body, weight: .medium)
                        .foregroundStyle(chosen ? .white : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .grownFrame(height: Self.height)
                        .background(chosen ? Theme.ink : Color.black.opacity(0.05), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PlainControlStyle())
                .accessibilityLabel(AlertWords.day(day))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        #if os(iOS)
            // Seven letters beside each other have no room for more.
            .barTextSize()
        #endif
        .padding(.vertical, 2)
        .animation(Motion.reveal, value: form.days)
    }
}
