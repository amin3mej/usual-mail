import SwiftUI

/// What is asked in the system's dialog before something is done that can't be taken back, or not wholly.
struct Question: Equatable {
    let title: String
    let words: String
    let button: String
}

extension View {
    /// Asks `question` while `isPresented`; `yes` runs when it is answered with its button.
    func question(_ question: Question?, isPresented: Binding<Bool>, yes: @escaping () -> Void) -> some View {
        self.question(
            question?.title ?? "", isPresented: isPresented, presenting: question, words: \.words, button: \.button
        ) { _ in yes() }
    }
}
