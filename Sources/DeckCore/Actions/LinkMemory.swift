/// Remembers which link was last used in each browser, so tapping a link key whose browser is
/// hidden can bring it back as it was instead of opening the page again.
public struct LinkMemory: Sendable {
    private var last: [String: Action] = [:]

    public init() {}

    /// The link was opened.
    public mutating func used(_ link: Action, in browser: String) { last[browser] = link }

    /// The browser was hidden with this key. A key that opens the browser itself, not a link, leaves
    /// the last link as it was: that page is still what you left there.
    public mutating func hid(_ opener: Action, in browser: String) {
        if case .openURL = opener { last[browser] = opener } else if last[browser] == nil { last[browser] = opener }
    }

    /// True if a hidden browser should just be shown. False if a *different* link was used there
    /// last: keys can share a browser, and pressing another one has to open its own page.
    public func shouldOnlyShow(_ link: Action, in browser: String) -> Bool {
        last[browser].map { $0 == link } ?? true
    }
}
