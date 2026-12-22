/// Does one thing after another, in the order they came: clicks, keys, and whatever moves the mouse or the windows.
/// The rest doesn't wait for it, so a slow drop holds up neither pictures nor files.
final class InputLane {
    typealias Work = @MainActor () async -> Void

    private let add: AsyncStream<Work>.Continuation
    private var isEnded = false

    init() {
        let (work, add) = AsyncStream<Work>.makeStream()
        self.add = add
        Task { for await next in work { await next() } }
    }

    func run(_ work: @escaping Work) {
        add.yield { [weak self] in if self?.isEnded == false { await work() } }
    }

    /// Waits for its turn, and returns the answer. False if the session ended before.
    func ask(_ work: @escaping () async -> Bool) async -> Bool {
        await withCheckedContinuation { done in
            let result = add.yield { [weak self] in done.resume(returning: self?.isEnded == false ? await work() : false) }
            if case .terminated = result { done.resume(returning: false) }
        }
    }

    /// Lets what is under way come to its end, since half a click or drag would leave a button down. Then only `last` follows.
    func end(_ last: @escaping Work) {
        isEnded = true
        add.yield(last)
        add.finish()
    }
}
