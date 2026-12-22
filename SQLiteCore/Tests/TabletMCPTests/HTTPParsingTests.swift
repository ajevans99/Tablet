import Foundation
import Testing

@testable import TabletMCP

struct HTTPParsingTests {
    private func parse(_ chunks: [String], limits: (header: Int, body: Int)? = nil) throws -> [HTTPRequestParser.Event] {
        var parser = HTTPRequestParser()
        if let limits {
            parser.maxHeaderBytes = limits.header
            parser.maxBodyBytes = limits.body
        }
        var events: [HTTPRequestParser.Event] = []
        for chunk in chunks {
            parser.append(Data(chunk.utf8))
            while let event = try parser.next() { events.append(event) }
        }
        return events
    }

    private func requests(_ events: [HTTPRequestParser.Event]) -> [HTTPMessage] {
        events.compactMap { if case .request(let message) = $0 { message } else { nil } }
    }

    @Test func readsContentLengthBodyArrivingInPieces() throws {
        let events = try parse([
            "POST /mcp?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nMcp-Method: tools/list\r\nContent-Le",
            "ngth: 11\r\n\r\nhello",
            " world",
        ])
        let message = try #require(requests(events).first)
        #expect(events.count == 1)
        #expect(message.method == "POST")
        #expect(message.path == "/mcp")
        #expect(message.value(of: "mcp-method") == "tools/list")
        #expect(String(decoding: message.body, as: UTF8.self) == "hello world")
        #expect(message.keepsAlive)
    }

    @Test func readsChunkedBodyWithExtensionsAndTrailers() throws {
        let events = try parse([
            "POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5;name=x\r\nhello\r\n",
            "6\r\n world\r\n0\r\nX-Trailer: 1\r\n",
            "\r\n",
        ])
        let message = try #require(requests(events).first)
        #expect(String(decoding: message.body, as: UTF8.self) == "hello world")
    }

    @Test func readsPipelinedRequestsInOrder() throws {
        let events = try parse([
            "POST /a HTTP/1.1\r\nContent-Length: 1\r\n\r\nAGET /b HTTP/1.1\r\nConnection: close\r\n\r\n"
        ])
        let messages = requests(events)
        #expect(messages.map(\.path) == ["/a", "/b"])
        #expect(messages.map(\.keepsAlive) == [true, false])
    }

    @Test func asksToContinueOnceBeforeTheBody() throws {
        let events = try parse([
            "POST /mcp HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n",
            "{",
            "}",
        ])
        #expect(events.first == .sendContinue)
        #expect(events.count == 2)
        #expect(requests(events).first?.body == Data("{}".utf8))
    }

    @Test func keepsRepeatedFieldLinesForTheTransport() throws {
        let message = try #require(requests(try parse(["POST / HTTP/1.1\r\nMcp-Name: a\r\nmcp-name: b\r\n\r\n"])).first)
        #expect(message.fields.filter { $0.name.lowercased() == "mcp-name" }.count == 2)
        #expect(message.value(of: "Mcp-Name") == "a, b")
    }

    @Test func http10ClosesUnlessAskedToKeepAlive() throws {
        let messages = requests(try parse(["GET / HTTP/1.0\r\n\r\nGET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"]))
        #expect(messages.map(\.keepsAlive) == [false, true])
    }

    @Test(arguments: [
        ("POST / HTTP/1.1\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n", 400),
        ("POST / HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\n", 400),
        ("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", 400),
        ("POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n", 501),
        ("POST / HTTP/2\r\n\r\n", 400),
        ("POST /\r\n\r\n", 400),
        ("POST / HTTP/1.1\r\n Folded: yes\r\n\r\n", 400),
        ("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", 400),
        ("POST / HTTP/1.1\r\nContent-Length: 100\r\n\r\n", 413),
        ("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n80\r\n", 413),
    ])
    func refusesRequestsItCantFrameSafely(request: String, status: Int) {
        #expect {
            _ = try parse([request], limits: (header: 1024, body: 64))
        } throws: { error in
            (error as? HTTPParseError)?.status == status
        }
    }

    @Test func refusesAChunkSizeThatWouldOverflow() {
        // 1 byte, then a chunk of Int.max bytes: adding them would trap.
        #expect(throws: HTTPParseError.bodyTooLarge) {
            _ = try parse(["POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nA\r\n7fffffffffffffff\r\n"])
        }
    }

    @Test func refusesChunkFramingThatNeverEnds() {
        let head = "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        #expect(throws: HTTPParseError.malformed("chunk size line too long")) {
            _ = try parse([head + "1" + String(repeating: ";", count: 2000)])
        }
        #expect(throws: HTTPParseError.headersTooLarge) {
            _ = try parse([head + "0\r\nX: " + String(repeating: "a", count: 2000)], limits: (header: 1024, body: 64))
        }
        #expect(throws: HTTPParseError.headersTooLarge) {
            _ = try parse([head + "0\r\n" + String(repeating: "X: a\r\n", count: 200)], limits: (header: 1024, body: 64))
        }
    }

    @Test func refusesHeadersOverTheLimitBeforeTheyEnd() {
        #expect(throws: HTTPParseError.headersTooLarge) {
            _ = try parse(["GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 2000)], limits: (header: 1024, body: 64))
        }
    }

    @Test func responseHeadDropsLineBreaksFromValues() {
        let head = String(decoding: HTTPResponseHead.encode(status: 200, fields: [("X", "a\r\nInjected: 1")]), as: UTF8.self)
        #expect(head == "HTTP/1.1 200 OK\r\nX: aInjected: 1\r\n\r\n")
    }

    @Test func tokensCompareOnlyWhenEqual() {
        #expect(AccessTokenValidator.constantTimeEquals(Array("secret".utf8), Array("secret".utf8)))
        #expect(!AccessTokenValidator.constantTimeEquals(Array("secret".utf8), Array("secreT".utf8)))
        #expect(!AccessTokenValidator.constantTimeEquals(Array("secret".utf8), Array("secret1".utf8)))
        #expect(!AccessTokenValidator.constantTimeEquals([], Array("a".utf8)))
    }
}
