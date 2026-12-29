/// Tells a tap, a double tap and a hold apart, waiting only as long as a key's own actions need:
/// - only a tap action: runs the moment the key goes down;
/// - with a hold action: a tap runs on release, a hold once the key has been down for `holdTime`;
/// - with a double-tap action: a tap runs once `doubleTapTime` has passed without a second press,
///   and a double tap runs on the second press.
///
/// Pure state; the caller runs the timers. Every wait has its own token, so a late timer from an
/// earlier press does nothing.
public struct PressTracker: Sendable {
    public static let holdTime: Duration = .milliseconds(500)
    /// Set from the config; applies from the next release on.
    public var doubleTapTime: Duration = .milliseconds(DeckConfig.defaultDoubleTapMs)

    public enum Step: Equatable, Sendable {
        case nothing
        case run(KeyTrigger)
        /// Call `elapsed` with this token after the given time.
        case wait(Duration, token: Int)
    }

    private enum State: Sendable {
        case down(token: Int, double: Bool)
        case tappedOnce(token: Int)
    }
    private var states: [Int: State] = [:]
    private var lastToken = 0

    public init() {}

    public mutating func keyDown(_ key: Int, double: Bool, hold: Bool) -> Step {
        if case .tappedOnce? = states.removeValue(forKey: key) { return .run(.double) }
        guard double || hold else { return .run(.tap) }
        lastToken += 1
        states[key] = .down(token: lastToken, double: double)
        return hold ? .wait(Self.holdTime, token: lastToken) : .nothing
    }

    public mutating func keyUp(_ key: Int) -> Step {
        guard case .down(_, let double)? = states.removeValue(forKey: key) else { return .nothing }
        guard double else { return .run(.tap) }
        lastToken += 1
        states[key] = .tappedOnce(token: lastToken)
        return .wait(doubleTapTime, token: lastToken)
    }

    public mutating func elapsed(_ key: Int, token: Int) -> KeyTrigger? {
        switch states[key] {
        case .down(token, _)?: states[key] = nil; return .hold
        case .tappedOnce(token)?: states[key] = nil; return .tap
        default: return nil
        }
    }

    /// Another key was pressed, so taps still waiting for a second one are final. Returns their keys.
    public mutating func finishTaps(except key: Int) -> [Int] {
        let done = states.compactMap { k, s -> Int? in
            if case .tappedOnce = s, k != key { return k } else { return nil }
        }.sorted()
        for k in done { states[k] = nil }
        return done
    }

    /// The keys now mean something else (page change, edit, disconnect): undecided presses do nothing.
    public mutating func cancelAll() { states.removeAll() }
}
