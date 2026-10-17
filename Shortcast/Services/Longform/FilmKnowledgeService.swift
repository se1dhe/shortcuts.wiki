import Foundation
import OSLog

/// Собирает интернет-досье фильма (Википедия + ключевые слова TMDB) для кино-эссе Shortcast Cinema.
/// Офлайн-деградируемый: любой сбой отдельного источника просто опустошает его часть;
/// досье не собирается только если пусто всё.
actor FilmKnowledgeService {

    private static let logger = Logger(subsystem: "app.shortcast", category: "FilmKnowledge")

    private static let maxExtractChars = 12_000
    private static let wikiHosts = ["ru.wikipedia.org", "en.wikipedia.org"]

    private let session: URLSession
    private let userAgent = "Shortcast/1.0 (film essay generator)"

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config)
    }

    /// Возвращает досье фильма; nil — когда не удалось собрать ни одного источника (офлайн/нет TMDB).
    func fetchDossier(
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        tmdbId: Int? = nil,
        tmdbAPIKey: String? = nil
    ) async -> FilmDossier? {
        Self.logger.info("Запрос интернет-досье фильма «\(title, privacy: .public)»")
        async let wikiExtract = fetchWikiExtract(title: title, originalTitle: originalTitle, year: year)
        async let keywords = fetchTMDBKeywords(tmdbId: tmdbId, apiKey: tmdbAPIKey)

        let extract = await wikiExtract
        let words = await keywords

        guard !extract.isEmpty || !words.isEmpty else {
            Self.logger.info("Досье фильма «\(title, privacy: .public)» не собрано — нет источников (офлайн/сбой)")
            return nil
        }
        Self.logger.info("Досье фильма «\(title, privacy: .public)» собрано: \(extract.count, privacy: .public) символов Википедии, \(words.count, privacy: .public) ключевых слов TMDB")
        return FilmDossier(
            sourceTitle: title,
            wikiExtract: extract,
            tmdbKeywords: words,
            fetchedAt: Date().timeIntervalSince1970
        )
    }

    // MARK: - Wikipedia

    private func fetchWikiExtract(title: String, originalTitle: String?, year: Int?) async -> String {
        var queries: [String] = []
        let candidates = [title, originalTitle]
            .compactMap { $0 }
            .map(Self.stripYear)
            .filter { !$0.isEmpty }
        for t in candidates {
            queries.append("\(t) (фильм)")
            queries.append("\(t) (film)")
            queries.append(t)
        }
        var seen = Set<String>()
        queries = queries.filter { seen.insert($0).inserted }

        for host in Self.wikiHosts {
            for query in queries {
                guard let resolved = await resolveWikiTitle(query, host: host),
                      let extract = await fetchPlainExtract(host: host, title: resolved) else {
                    continue
                }
                return extract
            }
        }
        return ""
    }

    /// opensearch: резолвит запрос в точный заголовок статьи (namespace 0, первое попадание)
    private func resolveWikiTitle(_ query: String, host: String) async -> String? {
        var components = URLComponents(string: "https://\(host)/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "opensearch"),
            URLQueryItem(name: "search", value: query),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "namespace", value: "0"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        return Self.parseOpenSearchTitles(from: data).first
    }

    /// action=query&prop=extracts: плоский текст статьи (урезан до лимита на клиенте)
    private func fetchPlainExtract(host: String, title: String) async -> String? {
        var components = URLComponents(string: "https://\(host)/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "titles", value: title)
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        return Self.parseWikiExtract(from: data)
    }

    /// Парсит тело opensearch-ответа ([запрос, [заголовки...], ...]) в список заголовков
    static func parseOpenSearchTitles(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count > 1,
              let hits = json[1] as? [String] else {
            return []
        }
        return hits
    }

    /// Парсит тело action=query&prop=extracts в плоский текст первой страницы с извлечением
    static func parseWikiExtract(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else {
            return nil
        }
        for (_, value) in pages {
            if let page = value as? [String: Any],
               let extract = page["extract"] as? String,
               !extract.isEmpty {
                return String(extract.prefix(maxExtractChars))
            }
        }
        return nil
    }

    /// «Бегущий по лезвию (1982)» -> «Бегущий по лезвию»
    private static func stripYear(_ title: String) -> String {
        var result = title
        if let range = result.range(of: #"\s*\(?\b\d{4}\b\)?\s*$"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        result = result.replacingOccurrences(
            of: #"\s*\(\s*\d{4}\s*\)"#,
            with: "",
            options: .regularExpression
        )
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - TMDB

    private func fetchTMDBKeywords(tmdbId: Int?, apiKey: String?) async -> [String] {
        guard let tmdbId, let key = apiKey?.trimmed, !key.isEmpty else { return [] }
        let service = TMDBService(apiKey: key)
        return (try? await service.keywords(movieID: tmdbId)) ?? []
    }
}
