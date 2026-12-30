import XCTest
@testable import Quotepad

final class LinkAddressTests: XCTestCase {
    func testAllowed() {
        XCTAssertEqual(LinkCommand.url(from: "https://example.com/a?b=1")?.absoluteString, "https://example.com/a?b=1")
        XCTAssertEqual(LinkCommand.url(from: "example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(LinkCommand.url(from: "  example.com/docs  ")?.absoluteString, "https://example.com/docs")
    }

    func testRejected() {
        XCTAssertNil(LinkCommand.url(from: "http://example.com"))
        XCTAssertNil(LinkCommand.url(from: "file:///etc/hosts"))
        XCTAssertNil(LinkCommand.url(from: "example.com/a b"))
        XCTAssertNil(LinkCommand.url(from: "localhost"))
        XCTAssertNil(LinkCommand.url(from: ""))
        XCTAssertNil(LinkCommand.url(from: "   "))
    }
}

@MainActor
final class LinkBoxTests: XCTestCase {
    func testTrigger() {
        XCTAssertEqual(NoteCodec.trigger("/g"), .link)
        XCTAssertEqual(NoteCodec.trigger("/ㅎ"), .link)
    }

    func testRoundTrip() {
        for text in ["a\n```url\nhttps://example.com\n```\nb", "```url\n\n```"] {
            let decoded = NoteCodec.decode(text, attributes: [:], host: nil)
            XCTAssertEqual(kinds(in: decoded), [.link])
            XCTAssertEqual(NoteCodec.encode(decoded), text)
        }
    }

    func testOtherFencesStayTheSame() {
        let text = "```\nsomeone@example.com\n```\n```sh\nnpm run dev\n```"
        let decoded = NoteCodec.decode(text, attributes: [:], host: nil)
        XCTAssertEqual(kinds(in: decoded), [.snippet, .command])
        XCTAssertEqual(NoteCodec.encode(decoded), text)
    }

    private func kinds(in string: NSAttributedString) -> [CodeBlockKind] {
        var kinds: [CodeBlockKind] = []
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let block = value as? CodeBlockAttachment { kinds.append(block.kind) }
        }
        return kinds
    }
}
