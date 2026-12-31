/// Undo and redo for one photo.
public struct EditHistory<State: Equatable> {
    public private(set) var current: State
    private var past: [State] = []
    private var future: [State] = []
    private let limit: Int

    public init(_ initial: State, limit: Int = 100) {
        current = initial
        self.limit = limit
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func record(_ state: State) {
        guard state != current else { return }
        past.append(current)
        if past.count > limit { past.removeFirst(past.count - limit) }
        future.removeAll()
        current = state
    }

    public mutating func undo() -> State? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        current = previous
        return previous
    }

    public mutating func redo() -> State? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        current = next
        return next
    }
}
