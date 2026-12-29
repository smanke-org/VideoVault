import SwiftUI

/// Whether this device shows pictures and titles. They start hidden, and by default hide again each time the library is opened.
public enum Veil {
    public static let shownKey = "showThumbnails", againKey = "hideThumbnailsAfterUnlock", name = "Show Thumbnails and Titles"
    public static func symbol(_ shown: Bool) -> String { shown ? "eye" : "eye.slash" }
}
/// A video's title, or a bar that's the same for every video while they're hidden.
public struct VideoTitle: View {
    let title: String, shown: Bool
    public init(_ title: String, shown: Bool) { self.title = title; self.shown = shown }
    public var body: some View { if shown { Text(title) } else { Text(verbatim: "Hidden title").redacted(reason: .placeholder).accessibilityLabel("Hidden title") } }
}
