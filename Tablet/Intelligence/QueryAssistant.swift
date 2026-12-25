import Foundation
import Observation

/// What Apple Intelligence is doing for one query: writing its SQL from a description, or
/// explaining it. Shown in a panel above the SQL.
@Observable
final class QueryAssistant {
    enum Panel {
        case request, explanation
    }

    enum Status: Equatable {
        case idle
        case working
        case failed(String)
    }

    var panel: Panel? {
        didSet { if panel != oldValue { stop() } }
    }
    /// The description being typed.
    var request = ""
    private(set) var status = Status.idle
    /// The explanation so far.
    var explanation = ""
    /// Bumped to move keyboard focus to the description.
    private(set) var focusRequests = 0
    /// The requests for focus already met, so a panel made again doesn't repeat the last one.
    @ObservationIgnored var metFocusRequests = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    var isWorking: Bool { status == .working }

    /// Opens the description and starts typing in it.
    func showRequest() {
        panel = .request
        focusRequests += 1
    }

    /// Runs `work`, replacing anything still running, and shows its error if it fails.
    func perform(_ work: @escaping () async throws -> Void) {
        task?.cancel()
        status = .working
        task = Task { [weak self] in
            do {
                try await work()
                guard !Task.isCancelled else { return }
                self?.status = .idle
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                let message = IntelligenceError(error).localizedDescription
                self?.status = .failed(message)
                Platform.announce(message)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        status = .idle
    }
}
