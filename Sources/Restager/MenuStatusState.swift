/// Persistent service status owns the baseline. Expiring notifications may
/// neither restore an old baseline nor overwrite a newer notification.
struct MenuStatusState {
    private(set) var text = "Status: -"
    private(set) var isVisible = false
    private var persistentText = "Status: -"
    private var persistentIsVisible = false
    private var generation: UInt64 = 0

    mutating func setPersistent(_ text: String, visible: Bool = true) {
        generation &+= 1
        persistentText = text
        self.text = text
        persistentIsVisible = visible
        isVisible = visible
    }

    mutating func flash(_ text: String) -> UInt64 {
        generation &+= 1
        self.text = text
        isVisible = true
        return generation
    }

    @discardableResult
    mutating func expire(_ token: UInt64) -> Bool {
        guard generation == token else { return false }
        text = persistentText
        isVisible = persistentIsVisible
        return true
    }
}
