/// Runs blocking file-system work away from the main thread (a slow or network volume must not
/// freeze the window) and returns its result.
public func offMainThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated, operation: work).value
}
