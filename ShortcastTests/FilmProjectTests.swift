import Testing
import Foundation
@testable import Shortcast

@Suite("FilmProject Tests")
struct FilmProjectTests {

    @Test("Project serialization and deserialization preserves full state")
    func testSerialization() throws {
        let testURL = URL(fileURLWithPath: "/tmp/interstellar.mp4")
        let concept = ThematicConcept(
            word: "ТЕРПЕНИЕ",
            tagline: "Испытание расстоянием и временем",
            philosophicalPremise: "Идеально раскрывает лейтмотив Купера через жертву временем",
            suggestedTitle: "Почему время — самое безжалостное измерение",
            accentColorHex: "#F5D020"
        )

        let candidate = ClipCandidate(
            start: 120.0,
            end: 175.0,
            why: "Кульминационный диалог о гравитации",
            hook: "Он понял это только спустя 20 лет...",
            overlay: "Тайная комната"
        )

        let project = FilmProject(
            sourceMovieURL: testURL,
            movieFileName: "interstellar.mp4",
            movieTitle: "Интерстеллар",
            movieYear: "2014",
            durationSeconds: 10140.0,
            discoveredConcepts: [concept],
            selectedConcept: concept,
            candidates: [candidate]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(project)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(FilmProject.self, from: data)

        #expect(restored.movieTitle == "Интерстеллар")
        #expect(restored.movieYear == "2014")
        #expect(restored.discoveredConcepts.count == 1)
        #expect(restored.discoveredConcepts.first?.word == "ТЕРПЕНИЕ")
        #expect(restored.candidates.count == 1)
        #expect(restored.candidates.first?.hook == "Он понял это только спустя 20 лет...")
    }

    @Test("FilmProjectService can save, load, and delete projects in custom storage")
    func testServiceStorage() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let service = FilmProjectService(storageDirectory: tempDir)

        let testURL = URL(fileURLWithPath: "/movies/whiplash.mkv")
        let project = FilmProject(
            sourceMovieURL: testURL,
            movieFileName: "whiplash.mkv",
            movieTitle: "Одержимость",
            durationSeconds: 6400.0
        )

        try await service.saveProject(project)

        let loaded = try await service.loadProject(for: testURL)
        #expect(loaded != nil)
        #expect(loaded?.movieTitle == "Одержимость")

        let all = try await service.listRecentProjects()
        #expect(all.count == 1)

        try await service.deleteProject(id: project.id)
        let afterDelete = try await service.loadProject(for: testURL)
        #expect(afterDelete == nil)

        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test("FilmProjectService loads project even if sourceMovieURL was deleted or file moved")
    func testMovedFileLoad() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let service = FilmProjectService(storageDirectory: tempDir)

        let oldURL = URL(fileURLWithPath: "/old/temp/input/Revolver.mkv")
        let project = FilmProject(
            sourceMovieURL: oldURL,
            movieFileName: "Revolver",
            movieTitle: "Револьвер",
            durationSeconds: 6700.0,
            fileSizeBytes: 8589934592
        )
        try await service.saveProject(project)

        // Incoming file is at completely different path
        let newURL = URL(fileURLWithPath: "/Users/se1dhe/Movies/Revolver.mkv")
        let loaded = try await service.loadProject(for: newURL)
        #expect(loaded != nil)
        #expect(loaded?.movieTitle == "Револьвер")

        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Essay Director: кэш-поля и tagline актов

    @Test("Легаси-JSON проекта без полей AI-режиссёра декодируется с nil")
    func testLegacyProjectWithoutEssayDirectorFields() throws {
        let legacy: [String: Any] = [
            "id": UUID().uuidString,
            "sourceMovieURL": "file:///tmp/old-film.mp4",
            "movieFileName": "old-film.mp4",
            "movieTitle": "Старый фильм",
            "durationSeconds": 120.0,
            "scenes": [],
            "discoveredConcepts": [],
            "candidates": [],
            "createdAt": Date().timeIntervalSinceReferenceDate,
            "updatedAt": Date().timeIntervalSinceReferenceDate
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let project = try JSONDecoder().decode(FilmProject.self, from: data)
        #expect(project.filmBeatMap == nil)
        #expect(project.essayReviewRating == nil)
        #expect(project.essayReviewNotes == nil)
    }

    @Test("Roundtrip проекта с бит-картой и полями ревью сохраняет значения")
    func testProjectEssayDirectorFieldsRoundtrip() throws {
        let project = FilmProject(
            sourceMovieURL: URL(fileURLWithPath: "/tmp/revolver.mkv"),
            movieFileName: "revolver.mkv",
            movieTitle: "Револьвер",
            durationSeconds: 6000.0,
            filmBeatMap: FilmBeatMap(
                conceptWord: "Эго",
                movieTitle: "Револьвер",
                beats: [
                    FilmBeat(
                        name: "Правила игры",
                        positionPercentStart: 0.0,
                        positionPercentEnd: 22.0,
                        oneLine: "Знакомство с героем и его внутренним врагом"
                    )
                ]
            ),
            essayReviewRating: 8.5,
            essayReviewNotes: "Целостно, финал силён."
        )

        let data = try JSONEncoder().encode(project)
        let restored = try JSONDecoder().decode(FilmProject.self, from: data)

        #expect(restored.filmBeatMap == project.filmBeatMap)
        #expect(restored.filmBeatMap?.beats.first?.name == "Правила игры")
        #expect(restored.essayReviewRating == 8.5)
        #expect(restored.essayReviewNotes == "Целостно, финал силён.")
        #expect(restored.movieTitle == project.movieTitle)
        #expect(restored.durationSeconds == project.durationSeconds)
    }

    @Test("LongformAct без tagline декодируется из легаси-JSON арки")
    func testLongformActLegacyDecode() throws {
        let legacy = """
        {"type":"Хук и Тезис","title":"Иллюзия комфорта","dramaticBeat":"Вещи начинают владеть тобой","segments":[{"start":10.0,"end":70.0}]}
        """
        let act = try JSONDecoder().decode(LongformAct.self, from: Data(legacy.utf8))
        #expect(act.tagline == nil)
        #expect(act.type == .hook)
        #expect(act.title == "Иллюзия комфорта")
        #expect(act.segments == [TimeSegment(start: 10.0, end: 70.0)])
    }

    @Test("LongformAct с tagline проходит roundtrip; без tagline член-инициализация даёт nil")
    func testLongformActTaglineRoundtrip() throws {
        let act = LongformAct(
            type: .catharsis,
            title: "Мы встретились в странный период",
            dramaticBeat: "Катарсис освобождения",
            tagline: "Разрушение небоскрёбов",
            segments: [TimeSegment(start: 100.0, end: 160.0)]
        )
        let restored = try JSONDecoder().decode(LongformAct.self, from: JSONEncoder().encode(act))
        #expect(restored == act)
        #expect(restored.tagline == "Разрушение небоскрёбов")

        // Существующие call sites без tagline продолжают компилироваться (дефолт nil)
        let legacyShape = LongformAct(
            type: .catharsis,
            title: "Мы встретились в странный период",
            dramaticBeat: "Катарсис освобождения",
            segments: [TimeSegment(start: 100.0, end: 160.0)]
        )
        #expect(legacyShape.tagline == nil)
    }

    /// Форма арки ДО полей заземления (introQuote/introThesis/wordlessSpans/textsGrounded) —
    /// только те ключи, что писались в JSON ранее: декодер обязан принять её с дефолтами.
    private struct LegacyArcPayload: Encodable {
        let id: String
        let movieTitle: String
        let concept: ThematicConcept
        let acts: [LongformAct]
        let summary: String
        let mood: String
    }

    @Test("Легаси-арка без полей заземления декодируется с дефолтами и проходит roundtrip")
    func testLongformArcLegacyGroundingFields() throws {
        let legacy = LegacyArcPayload(
            id: "arc-legacy",
            movieTitle: "Старый фильм",
            concept: ThematicConcept(
                word: "Судьба",
                tagline: "Случайных встреч не бывает.",
                philosophicalPremise: "Каждый выбор предопределён.",
                suggestedTitle: "Ты когда-нибудь задумывался?"
            ),
            acts: [
                LongformAct(
                    type: .hook,
                    title: "Иллюзия комфорта",
                    dramaticBeat: "Вещи начинают владеть тобой",
                    segments: [TimeSegment(start: 10.0, end: 70.0)]
                )
            ],
            summary: "Сквозное эссе",
            mood: "dramatic"
        )
        let legacyData = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(LongformNarrativeArc.self, from: legacyData)

        #expect(decoded.introQuote == nil)
        // легаси-арка до появления интро-тезиса: decodeIfPresent, а не падение декодера
        #expect(decoded.introThesis == nil)
        #expect(decoded.wordlessSpans.isEmpty)
        #expect(decoded.textsGrounded == false)
        #expect(decoded.cultMoments.isEmpty)
        #expect(decoded.acts.first?.tagline == nil)

        // Roundtrip уже с новыми полями: значения сохраняются дословно
        var grounded = decoded
        grounded.introQuote = "в любой игре всегда есть соперник"
        grounded.introThesis = "Случайность — это маска выбора, который ты уже сделал."
        grounded.wordlessSpans = [TimeSegment(start: 4000.0, end: 4020.0)]
        grounded.textsGrounded = true

        let restored = try JSONDecoder().decode(LongformNarrativeArc.self, from: try JSONEncoder().encode(grounded))
        #expect(restored == grounded)
        #expect(restored.introQuote == "в любой игре всегда есть соперник")
        #expect(restored.introThesis == "Случайность — это маска выбора, который ты уже сделал.")
        #expect(restored.wordlessSpans == [TimeSegment(start: 4000.0, end: 4020.0)])
        #expect(restored.textsGrounded == true)
    }

    @Test("Пустой интро-тезис не добавляет в архив ключ: форма JSON не менялась")
    func testNilIntroThesisWritesNoKey() throws {
        let arc = LongformNarrativeArc(
            id: "arc-nil",
            movieTitle: "Фильм",
            concept: ThematicConcept(
                word: "Судьба",
                tagline: "Случайных встреч не бывает.",
                philosophicalPremise: "Каждый выбор предопределён.",
                suggestedTitle: "Ты когда-нибудь задумывался?"
            ),
            acts: [LongformAct(type: .hook, title: "Т", dramaticBeat: "Б",
                               segments: [TimeSegment(start: 10.0, end: 70.0)])],
            summary: "С",
            introQuote: "реплика из монтажа"
        )
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(arc)) as? [String: Any]
        #expect(object?["introQuote"] as? String == "реплика из монтажа")
        // nil поле не должно появляться в архиве как null — иначе его отсутствие в легаси
        // файлах и «пустое» значение нового файла стали бы разными случаями
        #expect(object?["introThesis"] == nil)
    }
}
