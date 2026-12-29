import XCTest
@testable import DokaFree

final class FilmRecommendationTests: XCTestCase {
    func testScenePicksMatchTheCameraCatalog() {
        XCTAssertEqual(PhotoScene.portrait.suggestedFilms.map(\.id), ["doka_portrait", "kodak_portra"])
        XCTAssertEqual(PhotoScene.landscape.suggestedFilms.map(\.id), ["fuji_chrome", "agfa_vista"])
        XCTAssertEqual(PhotoScene.food.suggestedFilms.map(\.id), ["kodak_gold", "kodak_portra"])
        XCTAssertEqual(PhotoScene.night.suggestedFilms.map(\.id), ["cinestill_800t", "ilford_hp5"])
        for scene in PhotoScene.allCases {
            let ids = scene.suggestedFilms.map(\.id)
            XCTAssertTrue((1...2).contains(ids.count))
            XCTAssertEqual(Set(ids).count, ids.count)
            XCTAssertFalse(ids.contains("natural"))
        }
    }

    func testOriginalCatalogAndPhotographerDefaults() {
        let ids = Set(FilmPreset.all.map(\.id))
        XCTAssertEqual(ids.count, 9)
        XCTAssertEqual(AIPhotographer.all.map(\.name), ["Romy", "Nick", "Mina", "Koji"])
        for photographer in AIPhotographer.all {
            XCTAssertTrue(ids.contains(photographer.defaultFilterId))
        }
    }
}
