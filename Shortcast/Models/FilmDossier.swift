import Foundation

/// Интернет-досье фильма: выдержка из Википедии + ключевые слова TMDB.
/// Запрашивается онлайн, кешируется в проекте; офлайн — тихо nil.
struct FilmDossier: Codable, Equatable, Sendable {
    /// Название фильма, под которым собрано досье
    var sourceTitle: String
    /// Плоский текст статьи Википедии (урезан на клиенте до ~12 000 символов)
    var wikiExtract: String
    /// Ключевые слова TMDB (может быть пустым при недоступности TMDB)
    var tmdbKeywords: [String]
    /// Дата сборки досье (timeIntervalSince1970)
    var fetchedAt: Double

    init(sourceTitle: String, wikiExtract: String, tmdbKeywords: [String], fetchedAt: Double = Date().timeIntervalSince1970) {
        self.sourceTitle = sourceTitle
        self.wikiExtract = wikiExtract
        self.tmdbKeywords = tmdbKeywords
        self.fetchedAt = fetchedAt
    }
}
