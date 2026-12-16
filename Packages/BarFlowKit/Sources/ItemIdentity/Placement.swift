/// Where a Bartop puts a **Menu bar item** (GLOSSARY): in the Menu bar, on the Shelf, or Hidden.
/// Lives here, next to `ItemKey`, so Bartops and engines share one vocabulary without depending on each other.
public enum Placement: String, Codable, Sendable, CaseIterable {
    case menuBar
    case shelf
    case hidden
}
