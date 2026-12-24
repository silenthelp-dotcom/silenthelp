import XCTest
@testable import SilentHelp

final class CareSearchTests: XCTestCase {
    func testZipUsesPathForm() {
        let links = CareSearch.links(place: "60504", kind: .general)
        XCTAssertEqual(links.count, 3)
        XCTAssertTrue(links.contains { $0.url.absoluteString == "https://www.psychologytoday.com/us/therapists/60504" })
        XCTAssertTrue(links.contains { $0.url.absoluteString == "https://findtreatment.gov/locator" })
        XCTAssertEqual(links.first { $0.title == "Psychology Today" }?.note, "US listings near 60504")
        let zip9 = CareSearch.links(place: "60504-1234", kind: .general)
        XCTAssertTrue(zip9.contains { $0.url.absoluteString == "https://www.psychologytoday.com/us/therapists/60504" })
    }

    func testCityIsPercentEncoded() {
        let links = CareSearch.links(place: " San José, CA ", kind: .community)
        let urls = links.map(\.url.absoluteString)
        XCTAssertFalse(urls.contains { $0.contains("sAddr") })
        XCTAssertTrue(urls.contains("https://www.psychologytoday.com/us/therapists?search=San%20Jos%C3%A9,%20CA"), "\(urls)")
        XCTAssertTrue(urls.contains { $0.hasPrefix("maps://?q=community%20mental%20health%20center&near=San%20Jos%C3%A9,%20CA") })
        let amp = CareSearch.links(place: "A&B=C+D?", kind: .general)
        XCTAssertFalse(amp.contains { $0.url.query?.contains("A&B") == true })
    }

    func testEmptyPlaceNoLinks() {
        XCTAssertTrue(CareSearch.links(place: "", kind: .general).isEmpty)
        XCTAssertTrue(CareSearch.links(place: "  \n ", kind: .adolescents).isEmpty)
    }

    func testAdolescentsKindSteersMapsQueryAndKeepsVerifiedPsychologyTodayForm() {
        let urls = CareSearch.links(place: "60504", kind: .adolescents).map(\.url.absoluteString)
        XCTAssertTrue(urls.contains("https://www.psychologytoday.com/us/therapists/60504"))
        XCTAssertTrue(urls.contains { $0.hasPrefix("maps://?q=licensed%20adolescent%20therapist&near=60504") })
    }

    func testPlaceIsCappedAt100Chars() {
        let links = CareSearch.links(place: String(repeating: "a", count: 300), kind: .general)
        XCTAssertTrue(links.contains { $0.url.absoluteString.hasSuffix("search=" + String(repeating: "a", count: 100)) })
    }
}
