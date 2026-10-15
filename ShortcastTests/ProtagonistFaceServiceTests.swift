import Testing
import Foundation
@testable import Shortcast

@Suite("Protagonist Face Service Tests")
struct ProtagonistFaceServiceTests {

    private typealias Item = (item: String, areaFraction: Double)

    private func pairKey(_ a: String, _ b: String) -> String {
        [a, b].sorted().joined(separator: "|")
    }

    @Test("Кластеризация выбирает самый тяжёлый кластер и возвращает его центроид")
    func testClusterPicksHeaviestClusterAndCentroid() {
        // Главный герой: частые небольшие планы (A1-A3); второстепенный: редкий крупный план (B1-B2)
        let table: [String: Float] = [
            pairKey("A1", "A2"): 5,
            pairKey("A2", "A3"): 6,
            pairKey("A1", "A3"): 40, // Всё ещё один кластер за счёт транзитивного объединения
            pairKey("B1", "B2"): 4
        ]
        let distance: (String, String) -> Float? = { a, b in table[pairKey(a, b)] ?? 40 }

        let items: [Item] = [
            (item: "A1", areaFraction: 0.06),
            (item: "A2", areaFraction: 0.06),
            (item: "A3", areaFraction: 0.06),
            (item: "B1", areaFraction: 0.10),
            (item: "B2", areaFraction: 0.08)
        ]

        // Вес A: 0.18 x (1 + 0.75) = 0.315 > вес B: 0.18 x (1 + 0.5) = 0.27
        let centroid = ProtagonistFaceService.clusteredCentroid(items, distance: distance)

        // Центроид A2: средняя дистанция (5 + 6) / 2 = 5.5, минимальная в кластере
        #expect(centroid == "A2")
    }

    @Test("Меньше двух принтов — результата нет (фолбэк на старую логику)")
    func testClusterRequiresAtLeastTwoPrints() {
        let items: [Item] = [(item: "A1", areaFraction: 0.2)]
        let centroid = ProtagonistFaceService.clusteredCentroid(items) { _, _ in 1.0 }
        #expect(centroid == nil)
    }

    @Test("Один кластер (все лица одного человека) — результата нет, героя не выделить")
    func testSingleClusterReturnsNil() {
        let items: [Item] = [
            (item: "A1", areaFraction: 0.1),
            (item: "A2", areaFraction: 0.1),
            (item: "A3", areaFraction: 0.1)
        ]
        let centroid = ProtagonistFaceService.clusteredCentroid(items) { _, _ in 5.0 }
        #expect(centroid == nil)
    }

    @Test("Дистанция выше порога разбивает лица на разных персонажей, побеждает крупнейший план")
    func testThresholdSplitsDifferentPersons() {
        let distance: (String, String) -> Float? = { a, b in a == b ? 0 : 12.0 } // 12 > 11
        let items: [Item] = [
            (item: "Hero", areaFraction: 0.5),
            (item: "Side", areaFraction: 0.4)
        ]
        let centroid = ProtagonistFaceService.clusteredCentroid(items, distance: distance)
        #expect(centroid == "Hero")
    }

    @Test("Имя главного героя — первый актёр в биллинге TMDB cast")
    func testProtagonistNameFromBilling() {
        let identity = MovieIdentity(
            id: "t-1",
            title: "Крёстный отец",
            originalTitle: nil,
            year: "1972",
            imdbRating: "9.2",
            rottenTomatoesScore: "97%",
            posterURL: nil,
            backdropURL: nil,
            overview: "",
            characters: ["Вито Корлеоне", "Майкл Корлеоне"],
            director: "Фрэнсис Форд Коппола",
            genres: []
        )
        #expect(ProtagonistFaceService.protagonistName(from: identity) == "Вито Корлеоне")
        #expect(ProtagonistFaceService.protagonistName(from: nil) == nil)
    }
}
