import SwiftUI

/// The system's own controls in Settings and its sheets, at the text size. The iPhone's follow it by themselves, but
/// for a picker's row at the accessibility sizes (`MenuPicker`). The Mac draws their words at its standard size whatever
/// font they are in: here a button's and a picker's take a font of their own that grows, a date's field is the app's
/// (`DateField`), and switches take the larger sizes the system has. A form puts a picker's name where it belongs
/// beside a menu of the standard size, too high beside a larger one: there the row is the app's too. At the standard
/// text size every control and its row are the system's own.
extension View {
    /// The size the system's controls in it are drawn at; `small` where the design has the Mac's small ones.
    @ViewBuilder func systemControls(small: Bool = false) -> some View {
        #if os(macOS)
            modifier(SystemControls(small: small))
        #else
            self
        #endif
    }

    /// The system's bordered button; `prominent` in the tint, and `small` on the Mac, where the iPhone's stays a
    /// finger's size.
    @ViewBuilder func borderedButton(prominent: Bool = false, small: Bool = false) -> some View {
        #if os(macOS)
            buttonStyle(BorderedButton(prominent: prominent, small: small)).systemControls(small: small)
        #else
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        #endif
    }
}

extension View {
    /// A switch at the end of its row.
    @ViewBuilder func rowSwitch() -> some View {
        #if os(macOS)
            modifier(SwitchInRow())
        #else
            toggleStyle(.switch)
        #endif
    }
}

/// A row to choose one of a few: its name at the left, what is chosen at the right, opening them all as a menu.
struct MenuPicker<Choice: Hashable>: View {
    let title: String
    @Binding var chosen: Choice
    let choices: [Choice]
    let words: (Choice) -> String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ title: String, _ chosen: Binding<Choice>, _ choices: [Choice], _ words: @escaping (Choice) -> String) {
        self.title = title
        _chosen = chosen
        self.choices = choices
        self.words = words
    }

    var body: some View {
        #if os(macOS)
            if textSize > .large {
                HStack(spacing: 12) {
                    name.accessibilityHidden(true)
                    Spacer(minLength: 0)
                    picker.labelsHidden().fixedSize()
                }
            } else {
                picker
            }
        #else
            if textSize.isAccessibilitySize { stacked } else { picker }
        #endif
    }

    private var name: some View {
        Text(verbatim: title).foregroundStyle(Theme.ink)
    }

    private var picker: some View {
        Picker(selection: $chosen) {
            offered
        } label: {
            name
        }
        .pickerStyle(.menu)
        .tint(Theme.secondary)
    }

    private var offered: some View {
        ForEach(choices, id: \.self) { SettingsView.choice(words($0)).tag($0) }
    }

    #if os(iOS)
        /// The system's row at these sizes, except that a value of two lines makes the row taller: the system's own
        /// lets it run past the row's top and bottom.
        private var stacked: some View {
            VStack(alignment: .leading, spacing: 4) {
                name.accessibilityHidden(true)
                Menu {
                    Picker(title, selection: $chosen) { offered }.pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: words(chosen)).multilineTextAlignment(.leading)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.secondary)
                    .contentShape(.rect)
                }
                .accessibilityLabel(title)
                .accessibilityValue(words(chosen))
            }
        }
    #endif
}

extension SettingsView {
    /// One of a menu picker's choices, and what the closed picker says when it is the chosen one.
    static func choice(_ title: String) -> some View {
        #if os(macOS)
            Text(verbatim: title).systemFace(SystemControls.words)
        #else
            Text(verbatim: title)
        #endif
    }
}

#if os(macOS)
    struct SystemControls: ViewModifier {
        /// The Mac's own size for a control's words, and for a small one's.
        static let words: CGFloat = 13
        static let smallWords: CGFloat = 11

        var small = false
        @Environment(\.dynamicTypeSize) private var textSize

        func body(content: Content) -> some View {
            content.controlSize(Self.size(small ? .small : .regular, at: textSize))
        }

        /// The system's size nearest to a control's at the standard text size, grown: by their heights.
        static func size(_ standard: SwiftUI.ControlSize, at textSize: DynamicTypeSize) -> SwiftUI.ControlSize {
            let sizes: [(size: SwiftUI.ControlSize, height: CGFloat)] = [
                (.mini, 16), (.small, 20), (.regular, 24), (.large, 28), (.extraLarge, 36),
            ]
            guard let height = sizes.first(where: { $0.size == standard })?.height else { return standard }
            let grown = height * TextSize.growth(textSize)
            return sizes.min { abs($0.height - grown) < abs($1.height - grown) }?.size ?? standard
        }
    }

    /// A form draws its switches at the system's smallest size, unless something around it has set another
    /// (`systemControls`): so the size is said here.
    private struct SwitchInRow: ViewModifier {
        @Environment(\.dynamicTypeSize) private var textSize

        func body(content: Content) -> some View {
            content.toggleStyle(.switch).controlSize(SystemControls.size(.mini, at: textSize))
        }
    }

    /// A time of day, or a day and a time, in the Mac's date field.
    struct DateField: NSViewRepresentable {
        let title: String
        @Binding var date: Date
        var elements: NSDatePicker.ElementFlags = .hourMinute
        var range: ClosedRange<Date>? = nil

        func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

        func makeNSView(context: Context) -> NSDatePicker {
            let field = NSDatePicker()
            field.datePickerStyle = .textFieldAndStepper
            field.target = context.coordinator
            field.action = #selector(Coordinator.changed)
            return field
        }

        func updateNSView(_ field: NSDatePicker, context: Context) {
            let (textSize, environment) = (context.environment.dynamicTypeSize, context.environment)
            context.coordinator.date = $date
            field.setAccessibilityLabel(title)
            field.datePickerElements = elements
            (field.minDate, field.maxDate) = (range?.lowerBound, range?.upperBound)
            (field.timeZone, field.locale) = (environment.timeZone, environment.locale)
            field.isEnabled = environment.isEnabled
            field.controlSize = Self.size(at: textSize)
            field.font = .systemFont(ofSize: SystemControls.words * TextSize.growth(textSize))
            if field.dateValue != date { field.dateValue = date }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSDatePicker, context: Context) -> CGSize? {
            nsView.fittingSize
        }

        private static func size(at textSize: DynamicTypeSize) -> NSControl.ControlSize {
            switch SystemControls.size(.regular, at: textSize) {
            case .large: .large
            case .extraLarge: .extraLarge
            default: .regular
            }
        }

        @MainActor final class Coordinator: NSObject {
            var date: Binding<Date>

            init(date: Binding<Date>) { self.date = date }

            @objc func changed(_ field: NSDatePicker) { date.wrappedValue = field.dateValue }
        }
    }

    private struct BorderedButton: PrimitiveButtonStyle {
        let prominent: Bool
        let small: Bool

        func makeBody(configuration: Configuration) -> some View {
            let button = Button(role: configuration.role, action: configuration.trigger) {
                configuration.label.systemFace(small ? SystemControls.smallWords : SystemControls.words)
            }
            if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
        }
    }
#endif
