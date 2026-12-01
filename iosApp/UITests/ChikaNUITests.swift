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
        Thread.sleep(forTimeInterval: 10)   // covers
        closeCheck(app, wait: 15)
        capture("02-store", app)

        let category = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "category-")).firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 120))
        category.tap()
        XCTAssertTrue(app.buttons["genre-0"].waitForExistence(timeout: 30))
        capture("02b-category", app)
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()

        let site = app.buttons["site-en.weebcentral"]
        let chips = app.scrollViews["siteChips"]
        XCTAssertTrue(chips.waitForExistence(timeout: 10))
        for _ in 0..<6 where !site.isHittable { chips.swipeLeft() }
        XCTAssertTrue(site.isHittable)
        site.tap()
        let siteCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "card-row:")).firstMatch
        XCTAssertTrue(siteCard.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 5)
        capture("02e-site", app)
        siteCard.tap()
        XCTAssertTrue(app.staticTexts["chaptersLoaded"].waitForExistence(timeout: 60))
        capture("02f-site-series", app)
        let follow = app.buttons["followButton"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        capture("02g-followed", app)
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["card-following-0"].waitForExistence(timeout: 10))
        capture("02h-following", app)

        let store = app.scrollViews.firstMatch
        store.swipeUp()
        Thread.sleep(forTimeInterval: 3)
        capture("02c-store-more", app)
        store.swipeUp()
        Thread.sleep(forTimeInterval: 3)
        capture("02d-store-more", app)
        for _ in 0..<4 { store.swipeDown() }

        closeCheck(app)
        let search = app.textFields["storeSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("lore olympus\n")
        let result = app.buttons["result-0"]
        XCTAssertTrue(result.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 5)   // the results settle as other sites answer
        capture("03-results", app)
        // A tap can land while the grid is re-rendering; tap again if the title page didn't open.
        let chapters = app.staticTexts["chaptersLoaded"]
        for _ in 0..<3 where !chapters.exists {
            closeCheck(app)
            if result.waitForExistence(timeout: 10), result.isHittable { result.tap() }
            _ = chapters.waitForExistence(timeout: 40)
        }
        XCTAssertTrue(chapters.exists)
        Thread.sleep(forTimeInterval: 3)
        capture("03b-series-top", app)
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
        let read = app.buttons["read-1"]
        // A page can fail on a flaky connection; the download button then comes back, so try once more.
        for _ in 0..<2 where !read.exists {
            if download.exists, download.isHittable { download.tap() }
            _ = read.waitForExistence(timeout: 180)
        }
        XCTAssertTrue(read.exists)
        capture("05-downloaded", app)
        read.tap()

        XCTAssertTrue(app.buttons["readerBack"].waitForExistence(timeout: 20))
        capture("06-reader", app)

        // Webtoons open as one scrolling strip; switch to pages and jump to the last one, where the
        // next chapter (downloading in the background) is offered.
        let mode = app.buttons["readerMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        XCTAssertEqual(mode.value as? String, "Scroll")
        mode.tap()
        let scrubber = app.sliders.firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10))
        scrubber.adjust(toNormalizedSliderPosition: 1)
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Page ")).firstMatch
        func onLastPage() -> Bool {
            let parts = status.label.components(separatedBy: CharacterSet(charactersIn: " /")).filter { !$0.isEmpty }
            return parts.count >= 3 && parts[1] == parts[2]
        }
        for _ in 0..<40 where !onLastPage() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertTrue(onLastPage())
        let next = app.buttons["nextChapter"]
        XCTAssertTrue(next.waitForExistence(timeout: 30))
        let ready = NSPredicate(format: "label BEGINSWITH %@", "NEXT")
        for _ in 0..<2 where !ready.evaluate(with: next) {
            if next.label == "Retry" { next.tap() }
            _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: next)], timeout: 240)
        }
        XCTAssertTrue(ready.evaluate(with: next))
        capture("07-next-offered", app)
        next.tap()
        let firstPage = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Page 1/")).firstMatch
        XCTAssertTrue(firstPage.waitForExistence(timeout: 30))
        capture("08-next-chapter", app)

        app.buttons["readerBack"].tap()
        let navBack = app.navigationBars.buttons.firstMatch
        if navBack.waitForExistence(timeout: 10) { navBack.tap() }
        let storeBack = app.buttons["browseBack"]
        XCTAssertTrue(storeBack.waitForExistence(timeout: 10))
        storeBack.tap()
        let seriesCard = app.buttons["libraryseries-0"]
        XCTAssertTrue(seriesCard.waitForExistence(timeout: 20))
        capture("09-library", app)
        seriesCard.tap()
        XCTAssertTrue(app.buttons["serieschapter-1"].waitForExistence(timeout: 20))
        capture("10-library-series", app)

        // An add-on's own settings page (MangaDex has many).
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()
        let manage = app.buttons["manageAddons"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10))
        manage.tap()
        let filter = app.textFields["Filter add-ons"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        filter.typeText("mangadex\n")
        let gear = app.buttons["settings-multi.mangadex"]
        XCTAssertTrue(gear.waitForExistence(timeout: 30))
        gear.tap()
        Thread.sleep(forTimeInterval: 3)
        capture("11-addon-settings", app)
    }

    /// A live site may ask for a Cloudflare tick, which a test can't give: record the sheet, then close it.
    private func closeCheck(_ app: XCUIApplication, wait: TimeInterval = 0) {
        let check = app.staticTexts["browserCheck"]
        guard check.waitForExistence(timeout: wait) else { return }
        Thread.sleep(forTimeInterval: 3)
        capture("check", app)
        // A drag down closes the sheet, but one sometimes doesn't take.
        for _ in 0..<3 where check.exists {
            check.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            _ = check.waitForNonExistence(timeout: 5)
        }
        XCTAssertFalse(check.exists)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
