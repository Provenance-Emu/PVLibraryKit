import Combine

/// Bridges a single actor producer to synchronous Combine subscribers.
/// CurrentValueSubject serializes sends and subscription access internally. The subject
/// never escapes, there is no other mutable state, and every snapshot is Sendable.
final class ProgressRelay<Snapshot: Sendable>: @unchecked Sendable {
    private let subject: CurrentValueSubject<Snapshot, Never>

    init(_ initial: Snapshot) {
        subject = CurrentValueSubject(initial)
    }

    var publisher: AnyPublisher<Snapshot, Never> {
        subject.eraseToAnyPublisher()
    }

    func send(_ snapshot: Snapshot) {
        subject.send(snapshot)
    }
}
