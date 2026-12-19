/// Return off-thread work to the main actor. Ordered callbacks use
/// MainActorFIFO, which also schedules its drains here.
enum MainActorHop {
    static func post(_ body: @escaping @MainActor @Sendable () -> Void) {
        Task { @MainActor in body() }
    }
}
