import Foundation

extension OperationQueue {
    /// Admit async work through the shared queue without moving the syncer into a block.
    /// A canceled operation skips its execution block, but still invokes its completion block.
    func admitCloudSyncWork() async -> Bool {
        guard !Task.isCancelled else { return false }
        let ticket = BlockOperation {}
        let events = AsyncStream<Void> { continuation in
            ticket.completionBlock = { continuation.finish() }
        }
        addOperation(ticket)
        // AsyncStream also ends when the waiting task is canceled, even on a suspended queue.
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        if Task.isCancelled {
            ticket.cancel()
            return false
        }
        return !ticket.isCancelled
    }
}
