import XCTest

final class ChikaNUITests: XCTestCase {
    // Network-dependent live source and chapter. Run with a fresh app installation.
    func testBrowseDownloadRead() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let browse = app.buttons["browseButton"]
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        capture("01-library", app)
        browse.tap()

        let starter = app.buttons["addStarter"]
        XCTAssertTrue(starter.waitForExistence(timeout: 10))
        starter.tap()

        let firstCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "card-")).firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 240))
        capture("02-store", app)

        let category = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "category-")).firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 120))
        category.tap()
        XCTAssertTrue(app.buttons["genre-0"].waitForExistence(timeout: 30))
        capture("02b-category", app)
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()

        let search = app.textFields["storeSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("lore olympus\n")
        let result = app.buttons["result-0"]
        XCTAssertTrue(result.waitForExistence(timeout: 60))
        capture("03-results", app)
        result.tap()

        let chapters = app.staticTexts["chaptersLoaded"]
        XCTAssertTrue(chapters.waitForExistence(timeout: 60))
        let scroll = app.scrollViews["seriesScroll"]
        let sourceMenu = app.buttons["sourceMenu"]
        XCTAssertTrue(sourceMenu.waitForExistence(timeout: 20))
        for _ in 0..<4 where !sourceMenu.isHittable { scroll.swipeUp() }
        XCTAssertTrue(sourceMenu.isHittable)
        sourceMenu.tap()

        let webtoon = app.buttons["source-multi.webtoon"]
        XCTAssertTrue(webtoon.waitForExistence(timeout: 60))
        webtoon.tap()
        XCTAssertTrue(chapters.waitForExistence(timeout: 60))
        capture("04-series", app)

        let download = app.buttons["download-1"]
        for _ in 0..<40 where !download.isHittable { scroll.swipeUp(velocity: .fast) }
        XCTAssertTrue(download.isHittable)
        download.tap()

        let read = app.buttons["read-1"]
        XCTAssertTrue(read.waitForExistence(timeout: 180))
        capture("05-downloaded", app)
        read.tap()

        XCTAssertTrue(app.buttons["readerBack"].waitForExistence(timeout: 20))
        capture("06-reader", app)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
