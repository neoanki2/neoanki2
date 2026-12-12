import Foundation
import NeoAnkiCore

/// Display text for an item's source (ADR 0011), shared by Mac and iOS item
/// detail so both platforms describe provenance the same way.
public struct ItemSourcePresentation: Equatable, Sendable {
    /// The page or document title, else the link's host, else "Source".
    public let heading: String
    /// Only http and https links are ever opened.
    public let link: URL?
    /// The link's host, shown under a title so the destination is visible.
    public let host: String?
    public let excerpt: String?
    /// "Page 12" or "At 1:23"; nil for text quotes, whose position is the
    /// excerpt itself.
    public let position: String?
    public let capturedAt: Date
    /// The link to open: at the moment for a timestamp in a video the link can start at.
    public let openLink: URL?
    /// "Open at 1:23" when `openLink` starts at the moment.
    public let openTitle: String?

    public init(_ source: ItemSource) {
        let title = source.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLink = source.url.flatMap { url -> URL? in
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return url
        }
        let host = safeLink?.host(percentEncoded: false)
        heading = title?.isEmpty == false ? title! : host ?? "Source"
        link = safeLink
        self.host = title?.isEmpty == false ? host : nil
        let excerpt = source.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let excerpt, !excerpt.isEmpty {
            self.excerpt = excerpt
        } else if case let .textQuote(_, exact, _) = source.locator {
            self.excerpt = exact
        } else {
            self.excerpt = nil
        }
        position = source.locator.flatMap(Self.position)
        capturedAt = source.capturedAt
        if case let .timestamp(seconds)? = source.locator, let safeLink, let moment = Self.link(safeLink, at: seconds) {
            openLink = moment
            openTitle = "Open " + (position.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "")
        } else {
            openLink = safeLink
            openTitle = nil
        }
    }

    static let mediaFileExtensions: Set<String> = ["mp4", "m4v", "mov", "webm", "ogv", "mp3", "m4a", "ogg", "oga", "wav", "flac", "opus"]

    /// YouTube watch, short, and youtu.be links take `t=<seconds>s`; direct media files take a
    /// `#t=<seconds>` media fragment. Other pages cannot be opened at a moment.
    static func link(_ url: URL, at seconds: Double) -> URL? {
        guard seconds.isFinite, seconds >= 0, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else { return nil }
        let start = Int(seconds.rounded(.down))
        let youtube = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host)
            && (components.path == "/watch" || components.path.hasPrefix("/shorts/") || components.path.hasPrefix("/live/"))
        if youtube || host == "youtu.be" {
            var items = (components.queryItems ?? []).filter { $0.name != "t" && $0.name != "start" }
            items.append(URLQueryItem(name: "t", value: "\(start)s"))
            components.queryItems = items
            return components.url
        }
        guard mediaFileExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        components.fragment = "t=\(start)"
        return components.url
    }

    static func position(_ locator: ItemSourceLocator) -> String? {
        switch locator {
        case .textQuote:
            return nil
        case let .page(number):
            return "Page \(number)"
        case let .timestamp(seconds):
            let total = Int(seconds.rounded(.down))
            let hours = total / 3_600
            let minutes = total % 3_600 / 60
            let remainder = total % 60
            return hours > 0
                ? String(format: "At %d:%02d:%02d", hours, minutes, remainder)
                : String(format: "At %d:%02d", minutes, remainder)
        }
    }
}
