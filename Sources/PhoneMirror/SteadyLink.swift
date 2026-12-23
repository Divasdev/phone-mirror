import Foundation

/// Keeps a line to one phone open for as long as something needs it: when the connection drops, it waits for the
/// phone and opens a new one, and after a few tries it gives up and says so. Always the same phone, never another.
@MainActor
final class SteadyLink {
    enum State: Equatable {
        case off, connecting, live
        /// The connection dropped and is being looked for again.
        case reconnecting
        /// Given up. `tryAgain` starts over.
        case lost(PhoneLink.Problem)
    }

    private(set) var state = State.off { didSet { if state != oldValue { onState(state) } } }
    private(set) var link: PhoneLink?
    var onState: (State) -> Void = { _ in }

    /// A new link, with `onFrame` and `onSize` set, not opened yet.
    private let makeLink: () -> PhoneLink
    /// Waits until this phone is there again. False: it didn't come back.
    private let waitForPhone: () async -> Bool
    private var task: Task<Void, Never>?
    private var retries = 0
    private var hasWorked = false

    static let mostRetries = 3

    init(makeLink: @escaping () -> PhoneLink, waitForPhone: @escaping () async -> Bool) {
        self.makeLink = makeLink
        self.waitForPhone = waitForPhone
    }

    func start() {
        guard state == .off else { return }
        connect(.connecting)
    }

    func tryAgain() {
        guard case .lost = state else { return }
        retries = 0
        hasWorked = false
        connect(.connecting)
    }

    /// Ends it from every state, also in the middle of connecting.
    func stop() {
        task?.cancel()
        task = nil
        link?.close()
        link = nil
        state = .off
    }

    private func connect(_ new: State) {
        task?.cancel()
        let link = makeLink()
        self.link = link
        state = new
        link.onEnd = { [weak self, weak link] problem in
            guard let self, let link, self.link === link else { return }
            lost(problem, hadPicture: link.size != .zero)
        }
        task = Task {
            do {
                try await link.open()
                guard self.link === link else { return link.close() }
                state = .live
                // It has to last a while before the next interruption counts as a new one.
                try? await Task.sleep(for: .seconds(10))
                if self.link === link, !Task.isCancelled { retries = 0 }
            } catch {
                guard self.link === link else { return }
                lost(error as? PhoneLink.Problem ?? .lost(""), hadPicture: false)
            }
        }
    }

    private func lost(_ problem: PhoneLink.Problem, hadPicture: Bool) {
        link = nil
        if hadPicture { hasWorked = true }
        // What never worked won't work by repeating it.
        guard hasWorked, retries < Self.mostRetries, problem != .refused, problem != .noServer else { return state = .lost(problem) }
        retries += 1
        state = .reconnecting
        task?.cancel()
        task = Task {
            let isBack = await waitForPhone()
            guard !Task.isCancelled, state == .reconnecting else { return }
            if isBack { connect(.reconnecting) } else { state = .lost(problem) }
        }
    }
}
