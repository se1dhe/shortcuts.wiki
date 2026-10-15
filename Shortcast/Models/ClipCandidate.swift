import Foundation

/// One viral moment the Director (Qwen 3.5 9B) picked out of a long video's
/// transcript: a time range plus why it works and a suggested on-screen hook.
struct ClipCandidate: Codable, Sendable, Identifiable, Equatable {
    var id = UUID()
    /// Start offset in seconds.
    var start: Double
    /// End offset in seconds.
    var end: Double
    /// Editorial rationale ("why this is viral").
    var why: String
    /// Suggested scroll-stopping first line (used for the caption).
    var hook: String {
        didSet {
            let cleaned = hook.strippingHTMLTags
            if cleaned != hook {
                hook = cleaned
            }
        }
    }
    /// Short on-screen text hook (a few words) for the burned-in overlay.
    var overlay: String = ""
    
    /// Optional multi-segment narrative arc
    var segments: [TimeSegment]? = nil
    
    /// The mood profile assigned by the Director
    var mood: CinematicMoodProfile? = nil

    /// The calculated viral score (0-100)
    var viralScore: Int = 85

    /// The 3-platform caption package, when the Director writes it inline in the
    /// same pass (Qwen copywriter). Empty when captions are produced separately
    /// (Gemma copywriter, which watches each cut clip).
    var variants: [PostVariant] = []

    /// Сгенерированная вертикальная обложка 9:16 (TikTok / Reels / Shorts).
    var cover9x16URL: URL? = nil
    /// Сгенерированная квадратная обложка 1:1 (Telegram-посты).
    var cover1x1URL: URL? = nil

    init(
        id: UUID = UUID(),
        start: Double,
        end: Double,
        why: String,
        hook: String,
        overlay: String = "",
        segments: [TimeSegment]? = nil,
        mood: CinematicMoodProfile? = nil,
        viralScore: Int = 85,
        variants: [PostVariant] = [],
        cover9x16URL: URL? = nil,
        cover1x1URL: URL? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.why = why
        self.hook = hook.strippingHTMLTags
        self.overlay = overlay
        self.segments = segments
        self.mood = mood
        self.viralScore = viralScore
        self.variants = variants
        self.cover9x16URL = cover9x16URL
        self.cover1x1URL = cover1x1URL
    }

    enum CodingKeys: String, CodingKey {
        case id, start, end, why, hook, overlay, segments, mood, viralScore, variants
        case cover9x16URL, cover1x1URL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        why = try container.decode(String.self, forKey: .why)
        let rawHook = try container.decode(String.self, forKey: .hook)
        hook = rawHook.strippingHTMLTags
        overlay = try container.decodeIfPresent(String.self, forKey: .overlay) ?? ""
        segments = try container.decodeIfPresent([TimeSegment].self, forKey: .segments)
        mood = try container.decodeIfPresent(CinematicMoodProfile.self, forKey: .mood)
        viralScore = try container.decodeIfPresent(Int.self, forKey: .viralScore) ?? 85
        variants = try container.decodeIfPresent([PostVariant].self, forKey: .variants) ?? []
        cover9x16URL = try container.decodeIfPresent(URL.self, forKey: .cover9x16URL)
        cover1x1URL = try container.decodeIfPresent(URL.self, forKey: .cover1x1URL)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(why, forKey: .why)
        try container.encode(hook, forKey: .hook)
        try container.encode(overlay, forKey: .overlay)
        try container.encodeIfPresent(segments, forKey: .segments)
        try container.encodeIfPresent(mood, forKey: .mood)
        try container.encode(viralScore, forKey: .viralScore)
        try container.encode(variants, forKey: .variants)
        try container.encodeIfPresent(cover9x16URL, forKey: .cover9x16URL)
        try container.encodeIfPresent(cover1x1URL, forKey: .cover1x1URL)
    }

    var duration: Double { 
        if let segments = segments, !segments.isEmpty {
            return segments.reduce(0) { $0 + $1.duration }
        }
        return end - start 
    }

    /// `m:ss–m:ss`, e.g. `0:51–1:09`.
    var rangeLabel: String {
        Self.label(start) + "–" + Self.label(end)
    }

    private static func label(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
