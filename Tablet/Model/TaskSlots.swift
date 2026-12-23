/// A window's background work, one task for each purpose. Assigning a task to a slot cancels
/// the one it replaces, and ``cancelAll()`` stops everything when the window closes, so no task
/// outlives the window by being forgotten.
struct TaskSlots<Slot: Hashable> {
    private var tasks: [Slot: Task<Void, Never>] = [:]

    /// The task in `slot`, running or finished. Assigning cancels the task it replaces;
    /// assigning `nil` cancels it and empties the slot.
    subscript(slot: Slot) -> Task<Void, Never>? {
        get { tasks[slot] }
        set {
            if let old = tasks[slot], old != newValue { old.cancel() }
            tasks[slot] = newValue
        }
    }

    /// Empties `slot` without cancelling its task, for a task to call as it finishes.
    mutating func finish(_ slot: Slot) {
        tasks[slot] = nil
    }

    mutating func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
