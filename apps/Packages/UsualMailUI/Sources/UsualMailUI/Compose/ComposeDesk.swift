import SwiftUI
import UsualMailKit

/// The mails being written: on which store, and the composers that closed before the server had their words, which come
/// back with them. One for the app, as the Mac's composers are windows of their own beside the mail window.
@MainActor
@Observable
public final class ComposeDesk {
    public static let shared = ComposeDesk()

    /// The store mail is written on: the paired server's, or the sample's a person looks around in. Nil without either.
    public private(set) var store: MailStore?
    @ObservationIgnored private var kept: [ComposeTarget: ComposeModel] = [:]

    init() {}

    /// The mail window shows `store` now. Composers of another one close.
    func take(_ store: MailStore) {
        guard self.store !== store else { return }
        self.store = store
        kept = [:]
    }

    /// The server is forgotten, or the sample left: nothing can be written.
    func clear() {
        store = nil
        kept = [:]
    }

    /// The composer for `target`: the one that closed unsaved, else a new one. Nil with no store.
    func model(for target: ComposeTarget) -> ComposeModel? {
        guard let store else { return nil }
        return kept.removeValue(forKey: target) ?? ComposeModel(target, store: store)
    }

    /// Its window or sheet is gone, however that happened: keeps what is written on the server. True when it couldn't,
    /// so the composer has to come back with it (`model(for:)`).
    func closed(_ model: ComposeModel) async -> Bool {
        // On its way out, it finishes without its window, and comes back only if it stayed, with the reason.
        let wasSending = model.phase == .sending
        while model.phase == .sending {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return false }
        }
        guard model.phase == .writing else { return false }
        if !wasSending, await model.close() { return false }
        guard store === model.store else { return false }
        kept[model.target] = model
        return true
    }
}

/// A composer with its model, in a window or a sheet: opened for a target, saved when it goes, and shown again when it
/// couldn't be.
struct ComposeHost: View {
    let target: ComposeTarget
    /// Closes the window or the sheet.
    let close: () -> Void
    /// Opens one again.
    let reopen: @MainActor (ComposeTarget) -> Void
    @State private var model: ComposeModel?
    private var desk: ComposeDesk { .shared }

    var body: some View {
        ZStack {
            Color.white
            if let model, desk.store === model.store {
                ComposeView(model: model, leave: close)
                    .environment(model.store)
            }
        }
        .task {
            guard model == nil else { return }
            model = desk.model(for: target)
            if model == nil { close() }
        }
        .onChange(of: desk.store.map(ObjectIdentifier.init)) { _, store in
            // Another server, or none: what was being written belongs to the old one.
            if let model, store != ObjectIdentifier(model.store) { close() }
        }
        .onDisappear {
            guard let model else { return }
            let reopen = reopen
            Task {
                if await ComposeDesk.shared.closed(model) { reopen(model.target) }
            }
        }
    }
}
