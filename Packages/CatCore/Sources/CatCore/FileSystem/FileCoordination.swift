import Foundation

/// Coordinated access (`NSFileCoordinator`) to files another app may still be providing.
///
/// Some apps put a file on the clipboard before its content exists: Windows App (Remote Desktop)
/// lists an empty, full-size placeholder in its own container and fetches the content from the
/// remote PC only when someone asks to read it through a file coordinator, as Finder does. A plain
/// copy gets the placeholder's zeros.
public enum FileCoordination {
    /// Runs `body` while `urls` are held for reading (or, `forMoving`, for moving away): any app
    /// presenting them has finished writing first and doesn't change them until `body` returns.
    public static func access<T: Sendable>(
        _ urls: [URL], forMoving: Bool = false, _ body: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        guard !urls.isEmpty else { return try await body() }
        let intents = urls.map {
            forMoving ? NSFileAccessIntent.writingIntent(with: $0, options: .forMoving) : NSFileAccessIntent.readingIntent(with: $0)
        }
        // The accessor holds the files until it returns, so it waits (off the main thread) for
        // `body`, which runs on the main actor.
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return try await withCheckedThrowingContinuation { continuation in
            NSFileCoordinator(filePresenter: nil).coordinate(with: intents, queue: queue) { error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let finished = DispatchSemaphore(value: 0)
                Task { @MainActor in
                    do { continuation.resume(returning: try await body()) } catch { continuation.resume(throwing: error) }
                    finished.signal()
                }
                finished.wait()
            }
        }
    }
}
