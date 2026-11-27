import XCTest
@testable import Chika

final class PlayerJSONTests: XCTestCase {
    func testRustPageAndChapterJSON() throws {
        let fixture = #"{"entries":[{"key":"m","title":"Sample","cover":null,"artists":null,"authors":null,"description":null,"url":null,"tags":null,"status":"Unknown","content_rating":"Unknown","viewer":"RightToLeft","update_strategy":"Always","next_update_time":null,"chapters":[{"key":"c","title":null,"chapter_number":1.5,"volume_number":null,"date_uploaded":null,"scanlators":null,"url":null,"language":null,"thumbnail":null,"locked":false}]}],"has_next_page":true}"#
        let page = try PlayerPage(Data(fixture.utf8))
        XCTAssertTrue(page.hasNext)
        let manga = try XCTUnwrap(page.entries.first)
        XCTAssertEqual(manga.fields.key, "m")
        XCTAssertEqual(manga.fields.viewer, "RightToLeft")
        let chapter: PlayerChapter = try XCTUnwrap(manga.children("chapters").first)
        XCTAssertEqual(chapter.fields.chapter_number, 1.5)
        XCTAssertFalse(chapter.fields.locked)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? NSDictionary)
        let entries = try XCTUnwrap(original["entries"] as? [NSDictionary])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: manga.json) as? NSDictionary, entries.first)
        let chapters = try XCTUnwrap(entries.first?["chapters"] as? [NSDictionary])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: chapter.json) as? NSDictionary, chapters.first)
    }
}
