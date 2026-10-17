import Testing
import Foundation
import CoreGraphics
@testable import Shortcast

@Suite("Thumbnail Protagonist Scoring Tests")
struct ThumbnailProtagonistScoringTests {

    // MARK: - protagonistScoreDelta (чистая дельта протагониста)

    @Test("protagonistScoreDelta: +1000 за совпадение, -800 за чужое лицо, 0 без принта")
    func testProtagonistScoreDelta() {
        #expect(LongformThumbnailCandidateSelector.protagonistScoreDelta(hasPrint: true, selectedFaceMatches: true) == 1000.0)
        #expect(LongformThumbnailCandidateSelector.protagonistScoreDelta(hasPrint: true, selectedFaceMatches: false) == -800.0)
        #expect(LongformThumbnailCandidateSelector.protagonistScoreDelta(hasPrint: false, selectedFaceMatches: false) == 0.0)
        #expect(LongformThumbnailCandidateSelector.protagonistScoreDelta(hasPrint: false, selectedFaceMatches: true) == 0.0)
    }

    // MARK: - selectFace (какое лицо кадра попадёт на обложку)

    @Test("selectFace picks the best-matching (smallest distance) face, not the largest")
    func testSelectFacePicksBestMatchingFace() {
        // Лица отсортированы по убыванию площади (как возвращает detectFaces)
        let faces = [
            ThumbnailFaceCandidate(box: CGRect(x: 0.00, y: 0.00, width: 0.50, height: 0.50), protagonistDistance: 20.0), // крупнейшее, но чужое
            ThumbnailFaceCandidate(box: CGRect(x: 0.10, y: 0.10, width: 0.20, height: 0.20), protagonistDistance: 15.0), // тоже чужое
            ThumbnailFaceCandidate(box: CGRect(x: 0.20, y: 0.20, width: 0.15, height: 0.15), protagonistDistance: 9.0),  // герой
            ThumbnailFaceCandidate(box: CGRect(x: 0.30, y: 0.30, width: 0.10, height: 0.10), protagonistDistance: 5.0)   // герой, самое похожее
        ]

        let selected = LongformThumbnailCandidateSelector.selectFace(faces: faces, hasProtagonistPrint: true)
        #expect(selected?.matchesProtagonist == true)
        #expect(selected?.box == CGRect(x: 0.30, y: 0.30, width: 0.10, height: 0.10))
    }

    @Test("selectFace falls back to the largest face when no face matches the protagonist print")
    func testSelectFaceFallsBackToLargestWhenNoMatch() {
        let faces = [
            ThumbnailFaceCandidate(box: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5), protagonistDistance: 14.0),
            ThumbnailFaceCandidate(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), protagonistDistance: nil)
        ]

        let selected = LongformThumbnailCandidateSelector.selectFace(faces: faces, hasProtagonistPrint: true)
        #expect(selected?.matchesProtagonist == false)
        #expect(selected?.box == CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5))
    }

    @Test("selectFace keeps the largest-face behavior when no protagonist print exists")
    func testSelectFaceWithoutPrintKeepsLargestFace() {
        let faces = [
            ThumbnailFaceCandidate(box: CGRect(x: 0.0, y: 0.0, width: 0.4, height: 0.4), protagonistDistance: 3.0),
            ThumbnailFaceCandidate(box: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1), protagonistDistance: 30.0)
        ]

        let selected = LongformThumbnailCandidateSelector.selectFace(faces: faces, hasProtagonistPrint: false)
        #expect(selected?.matchesProtagonist == false)
        #expect(selected?.box == CGRect(x: 0.0, y: 0.0, width: 0.4, height: 0.4))
    }

    @Test("selectFace returns nil when no faces are detected")
    func testSelectFaceReturnsNilForEmptyInput() {
        #expect(LongformThumbnailCandidateSelector.selectFace(faces: [], hasProtagonistPrint: true) == nil)
        #expect(LongformThumbnailCandidateSelector.selectFace(faces: [], hasProtagonistPrint: false) == nil)
    }

    // MARK: - scoreCandidate (чистый скоринг кадра)

    /// Общие входные данные: время в «кульминационной» зоне (80) + оптимальная яркость (100)
    private func score(
        box: CGRect?,
        faceCount: Int,
        hasPrint: Bool,
        matches: Bool,
        allDistant: Bool = false
    ) -> Double {
        LongformThumbnailCandidateSelector.scoreCandidate(
            time: 60.0,
            luminance: 0.35,
            bestFaceBox: box,
            faceCount: faceCount,
            candidateTimes: [0.0, 100.0],
            hasProtagonistPrint: hasPrint,
            selectedFaceMatches: matches,
            allFacesDistant: allDistant
        )
    }

    @Test("scoreCandidate: hero frame beats a maximized-composition stranger close-up")
    func testMatchedHeroBeatsLargerStrangerCloseUp() {
        // Сценарий бага «Stelline вместо K»: огромный чужой одиночный крупный план
        // против мелкого героя в двухлицевом кадре — теперь кадр с героем побеждает
        let heroBox = CGRect(x: 0.55, y: 0.35, width: 0.16, height: 0.20)     // area 0.032, midX 0.63
        let strangerBox = CGRect(x: 0.50, y: 0.30, width: 0.45, height: 0.60) // area 0.27, midX 0.725

        let heroScore = score(box: heroBox, faceCount: 2, hasPrint: true, matches: true)
        let strangerScore = score(box: strangerBox, faceCount: 1, hasPrint: true, matches: false)

        #expect(heroScore > strangerScore)
    }

    @Test("scoreCandidate: +1000 / -800 deltas and exact old scores when print is nil")
    func testProtagonistDeltasAndNilPrintParity() {
        let box = CGRect(x: 0.5, y: 0.3, width: 0.2, height: 0.25) // area 0.05, midX 0.60

        let noPrint = score(box: box, faceCount: 1, hasPrint: false, matches: false)
        let withMatch = score(box: box, faceCount: 1, hasPrint: true, matches: true)
        let withMismatch = score(box: box, faceCount: 1, hasPrint: true, matches: false)

        // Точный прежний скоринг без принта: area 550 + трети 350 + одиночное лицо 450
        // + яркость 100 + кульминация 80 = 1530
        #expect(noPrint == 1530.0)
        #expect(withMatch == noPrint + 1000.0)
        #expect(withMismatch == noPrint - 800.0)
    }

    @Test("scoreCandidate keeps legacy penalties: no-face -1500 and allFacesDistant -100")
    func testLegacyPenaltiesUnchanged() {
        // Без лица: -1500; дельта протагониста не применяется (термин внутри блока лица)
        let noFace = score(box: nil, faceCount: 0, hasPrint: true, matches: false)
        #expect(noFace == -1500.0 + 100.0 + 80.0)

        // Все лица чужие + площадь >= 0.035: прежний штраф -100 поверх нового -800
        let distantBox = CGRect(x: 0.5, y: 0.3, width: 0.3, height: 0.2) // area 0.06, midX 0.65
        let allDistant = score(box: distantBox, faceCount: 1, hasPrint: true, matches: false, allDistant: true)
        #expect(allDistant == 550.0 + 350.0 + 450.0 - 800.0 - 100.0 + 100.0 + 80.0)
    }
}
