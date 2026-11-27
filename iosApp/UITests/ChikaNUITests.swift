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

        let addList = app.buttons["addSourceList"]
        XCTAssertTrue(addList.waitForExistence(timeout: 10))
        capture("02-browse-empty", app)
        addList.tap()

        let address = app.textFields["sourceListField"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        capture("03-manage", app)
        address.tap()
        address.typeText("https://aidoku-community.github.io/sources/index.min.json")
        app.buttons["sourceListAdd"].tap()

        let filter = app.textFields["Filter add-ons"]
        filter.tap()
        filter.typeText("multi.webtoon\n")
        let install = app.buttons["install-multi.webtoon"]
        XCTAssertTrue(install.waitForExistence(timeout: 60))
        if !install.isHittable { app.scrollViews.firstMatch.swipeUp() }
        install.tap()
        XCTAssertTrue(XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", "Remove"),
            object: install
        ).wait(timeout: 60))
        capture("04-installed", app)
        app.buttons["manageDone"].tap()

        let search = app.textFields["browseSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("lore olympus\n")
        let result = app.buttons["result-0"]
        XCTAssertTrue(result.waitForExistence(timeout: 60))
        capture("05-results", app)
        result.tap()

        let chapters = app.staticTexts["chaptersLoaded"]
        XCTAssertTrue(chapters.waitForExistence(timeout: 60))
        let download = app.buttons["download-1"]
        let scroll = app.scrollViews["mangaDetailScroll"]
        for _ in 0..<40 where !download.isHittable { scroll.swipeUp(velocity: .fast) }
        XCTAssertTrue(download.isHittable)
        capture("06-detail", app)
        download.tap()

        let read = app.buttons["read-1"]
        XCTAssertTrue(read.waitForExistence(timeout: 180))
        capture("07-downloaded", app)
        read.tap()

        XCTAssertTrue(app.buttons["readerBack"].waitForExistence(timeout: 20))
        capture("08-reader", app)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCTNSPredicateExpectation {
    func wait(timeout: TimeInterval) -> Bool {
        XCTWaiter.wait(for: [self], timeout: timeout) == .completed
    }
}
