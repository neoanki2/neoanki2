import Foundation

/// Where an item's content came from. Provenance is domain-neutral: a web
/// passage, a book page, or a moment in a recording all use the same record,
/// so later capture surfaces can reopen the source without new item fields.
/// It never affects card generation or scheduling.
public struct ItemSource: Codable, Equatable, Hashable, Sendable {
    public static let maximumTitleLength = 1_000
    public static let maximumURLLength = 2_048
    public static let maximumExcerptLength = 10_000
    public static let maximumQuoteContextLength = 256

    public var title: String?
    public var url: URL?
    /// The original selected text, kept verbatim even after fields are edited.
    public var excerpt: String?
    public var locator: ItemSourceLocator?
    public var capturedAt: Date

    public init(
        title: String? = nil,
        url: URL? = nil,
        excerpt: String? = nil,
        locator: ItemSourceLocator? = nil,
        capturedAt: Date = .now
    ) {
        self.title = title
        self.url = url
        self.excerpt = excerpt
        self.locator = locator
        self.capturedAt = capturedAt
    }

    /// Reasons a source cannot be stored; `nil` when the source is valid.
    public var validationFailure: String? {
        if let title, title.count > Self.maximumTitleLength {
            return "A source title can contain at most \(Self.maximumTitleLength) characters."
        }
        if let url {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  url.host?.isEmpty == false
            else {
                return "A source link must be an http or https URL."
            }
            if url.absoluteString.utf8.count > Self.maximumURLLength {
                return "A source link can contain at most \(Self.maximumURLLength) bytes."
            }
        }
        if let excerpt, excerpt.count > Self.maximumExcerptLength {
            return "A source excerpt can contain at most \(Self.maximumExcerptLength) characters."
        }
        if let failure = locator?.validationFailure { return failure }
        if title?.isEmpty != false, url == nil, excerpt?.isEmpty != false, locator == nil {
            return "A source needs a title, link, excerpt, or locator."
        }
        return nil
    }
}

/// A position inside the source. `textQuote` follows the W3C Web Annotation
/// TextQuoteSelector so the passage can be found again after page edits.
public enum ItemSourceLocator: Equatable, Hashable, Sendable {
    case textQuote(prefix: String, exact: String, suffix: String)
    case page(Int)
    case timestamp(seconds: Double)

    var validationFailure: String? {
        switch self {
        case let .textQuote(prefix, exact, suffix):
            if exact.isEmpty { return "A text-quote locator needs the quoted text." }
            if exact.count > ItemSource.maximumExcerptLength {
                return "A quoted passage can contain at most \(ItemSource.maximumExcerptLength) characters."
            }
            if prefix.count > ItemSource.maximumQuoteContextLength
                || suffix.count > ItemSource.maximumQuoteContextLength
            {
                return "Quote context can contain at most \(ItemSource.maximumQuoteContextLength) characters on each side."
            }
            return nil
        case let .page(number):
            return number >= 1 ? nil : "A page locator must be 1 or greater."
        case let .timestamp(seconds):
            return seconds.isFinite && seconds >= 0 ? nil : "A timestamp must be zero or more seconds."
        }
    }
}

extension ItemSourceLocator: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, prefix, exact, suffix, page, seconds
    }

    private enum Kind: String, Codable {
        case textQuote, page, timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .textQuote:
            self = .textQuote(
                prefix: try container.decodeIfPresent(String.self, forKey: .prefix) ?? "",
                exact: try container.decode(String.self, forKey: .exact),
                suffix: try container.decodeIfPresent(String.self, forKey: .suffix) ?? ""
            )
        case .page:
            self = .page(try container.decode(Int.self, forKey: .page))
        case .timestamp:
            self = .timestamp(seconds: try container.decode(Double.self, forKey: .seconds))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .textQuote(prefix, exact, suffix):
            try container.encode(Kind.textQuote, forKey: .kind)
            try container.encode(prefix, forKey: .prefix)
            try container.encode(exact, forKey: .exact)
            try container.encode(suffix, forKey: .suffix)
        case let .page(number):
            try container.encode(Kind.page, forKey: .kind)
            try container.encode(number, forKey: .page)
        case let .timestamp(seconds):
            try container.encode(Kind.timestamp, forKey: .kind)
            try container.encode(seconds, forKey: .seconds)
        }
    }
}
