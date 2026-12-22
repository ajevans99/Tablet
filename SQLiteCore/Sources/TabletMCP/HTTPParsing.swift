import Foundation

/// A header field line, as received.
struct HTTPField: Sendable, Equatable {
    var name: String
    var value: String
}

/// One HTTP/1.1 request read off a connection.
struct HTTPMessage: Sendable, Equatable {
    var method: String
    /// The request target, such as `/mcp?x=1`.
    var target: String
    /// `HTTP/1.1` or `HTTP/1.0`.
    var version: String
    var fields: [HTTPField]
    var body: Data

    /// The target without its query.
    var path: String { String(target.prefix { $0 != "?" }) }

    func value(of name: String) -> String? {
        let values = fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
        return values.isEmpty ? nil : values.joined(separator: ", ")
    }

    /// Whether the connection stays open after the response (RFC 9112 §9.3).
    var keepsAlive: Bool {
        let options = (value(of: "Connection") ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if options.contains("close") { return false }
        return version == "HTTP/1.1" || options.contains("keep-alive")
    }
}

/// Why a request couldn't be read. The connection is answered with ``status`` and closed.
enum HTTPParseError: Error, Equatable {
    case malformed(String)
    case headersTooLarge
    case bodyTooLarge
    case unsupportedTransferEncoding(String)

    var status: Int {
        switch self {
        case .malformed: 400
        case .headersTooLarge: 431
        case .bodyTooLarge: 413
        case .unsupportedTransferEncoding: 501
        }
    }

    var message: String {
        switch self {
        case .malformed(let reason): "Malformed request: \(reason)"
        case .headersTooLarge: "Request headers too large"
        case .bodyTooLarge: "Request body too large"
        case .unsupportedTransferEncoding(let coding): "Unsupported transfer coding: \(coding)"
        }
    }
}

/// Reads HTTP/1.1 requests from the bytes of a connection, as they arrive.
///
/// Handles `Content-Length` and `chunked` bodies, pipelined requests, and `Expect:
/// 100-continue` (curl sends it for bodies over 1 KB and waits a second for the interim
/// response). Refuses a request with both `Content-Length` and `Transfer-Encoding`, or with
/// differing lengths, rather than guess which one frames it.
struct HTTPRequestParser {
    enum Event: Equatable {
        case request(HTTPMessage)
        /// Send `100 Continue`, then keep reading the body.
        case sendContinue
    }

    var maxHeaderBytes = 64 * 1024
    var maxBodyBytes = 4 << 20
    /// The longest chunk-size line, extensions included.
    static let maxChunkLine = 1024

    private var buffer: [UInt8] = []
    /// The current request's `100 Continue` has been asked for.
    private var continued = false

    mutating func append(_ data: Data) {
        buffer.append(contentsOf: data)
    }

    /// The next event in the bytes received so far, or `nil` when more bytes are needed.
    mutating func next() throws(HTTPParseError) -> Event? {
        let bytes = buffer
        // A backstop for framing that never ends: no request needs more than its header, its
        // body and its chunks' framing.
        guard bytes.count <= maxHeaderBytes * 2 + maxBodyBytes * 2 else { throw .bodyTooLarge }
        guard let headerEnd = Self.find([13, 10, 13, 10], in: bytes, from: 0) else {
            if bytes.count > maxHeaderBytes { throw .headersTooLarge }
            return nil
        }
        guard headerEnd <= maxHeaderBytes else { throw .headersTooLarge }
        var message = try Self.head(bytes[..<headerEnd])
        let bodyStart = headerEnd + 4

        let codings = message.value(of: "Transfer-Encoding")
        let lengths = message.fields.filter { $0.name.caseInsensitiveCompare("Content-Length") == .orderedSame }.map(\.value)
        if codings != nil, !lengths.isEmpty { throw .malformed("both Content-Length and Transfer-Encoding") }

        let consumed: Int
        if let codings {
            let coding = codings.trimmingCharacters(in: .whitespaces).lowercased()
            guard coding == "chunked" else { throw .unsupportedTransferEncoding(coding) }
            guard let (body, end) = try chunkedBody(bytes, from: bodyStart) else { return askToContinue(message) }
            message.body = body
            consumed = end
        } else {
            let values = Set(lengths.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) })
            guard values.count <= 1 else { throw .malformed("conflicting Content-Length") }
            var length = 0
            if let value = values.first {
                guard let parsed = Int(value), parsed >= 0, value.allSatisfy(\.isASCII) else { throw .malformed("bad Content-Length") }
                length = parsed
            }
            guard length <= maxBodyBytes else { throw .bodyTooLarge }
            guard bytes.count - bodyStart >= length else { return askToContinue(message) }
            message.body = Data(bytes[bodyStart..<bodyStart + length])
            consumed = bodyStart + length
        }
        buffer.removeFirst(consumed)
        continued = false
        return .request(message)
    }

    private mutating func askToContinue(_ message: HTTPMessage) -> Event? {
        guard !continued, message.version == "HTTP/1.1",
            message.value(of: "Expect")?.lowercased() == "100-continue"
        else { return nil }
        continued = true
        return .sendContinue
    }

    private static func head(_ bytes: ArraySlice<UInt8>) throws(HTTPParseError) -> HTTPMessage {
        // Field values are ISO-8859-1 at worst; Latin-1 decodes any byte sequence.
        guard let text = String(bytes: bytes, encoding: .isoLatin1) else { throw .malformed("unreadable header") }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, !requestLine[0].isEmpty, !requestLine[1].isEmpty else { throw .malformed("bad request line") }
        let version = String(requestLine[2])
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else { throw .malformed("unsupported version \(version)") }
        var fields: [HTTPField] = []
        for line in lines {
            guard let first = line.first, first != " ", first != "\t" else { throw .malformed("folded or empty header line") }
            guard let colon = line.firstIndex(of: ":") else { throw .malformed("header line without a colon") }
            let name = String(line[..<colon])
            guard !name.contains(where: { $0 == " " || $0 == "\t" }) else { throw .malformed("space in header name") }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            fields.append(HTTPField(name: name, value: value))
        }
        return HTTPMessage(method: String(requestLine[0]), target: String(requestLine[1]), version: version, fields: fields, body: Data())
    }

    /// The decoded body and the index after it (and its trailers), or `nil` if incomplete.
    private func chunkedBody(_ bytes: [UInt8], from start: Int) throws(HTTPParseError) -> (Data, Int)? {
        var body = Data()
        var position = start
        while true {
            guard let lineEnd = Self.find([13, 10], in: bytes, from: position) else {
                if bytes.count - position > Self.maxChunkLine { throw .malformed("chunk size line too long") }
                return nil
            }
            guard lineEnd - position <= Self.maxChunkLine else { throw .malformed("chunk size line too long") }
            let sizeText = String(decoding: bytes[position..<lineEnd], as: UTF8.self)
                .prefix { $0 != ";" }
                .trimmingCharacters(in: .whitespaces)
            guard !sizeText.isEmpty, sizeText.count <= 16, let size = Int(sizeText, radix: 16), size >= 0 else {
                throw .malformed("bad chunk size")
            }
            position = lineEnd + 2
            if size == 0 {
                // Trailer fields, then an empty line.
                let trailers = position
                while true {
                    guard let end = Self.find([13, 10], in: bytes, from: position) else {
                        if bytes.count - trailers > maxHeaderBytes { throw .headersTooLarge }
                        return nil
                    }
                    guard end - trailers <= maxHeaderBytes else { throw .headersTooLarge }
                    let isEmpty = end == position
                    position = end + 2
                    if isEmpty { return (body, position) }
                }
            }
            // Subtracting can't overflow; adding a size near Int.max to the body so far could.
            guard size <= maxBodyBytes - body.count else { throw .bodyTooLarge }
            guard bytes.count >= position + size + 2 else { return nil }
            guard bytes[position + size] == 13, bytes[position + size + 1] == 10 else { throw .malformed("chunk without CRLF") }
            body.append(contentsOf: bytes[position..<position + size])
            position += size + 2
        }
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= needle.count, start <= bytes.count - needle.count else { return nil }
        for index in start...(bytes.count - needle.count) where bytes[index] == needle[0] {
            if bytes[index..<index + needle.count].elementsEqual(needle) { return index }
        }
        return nil
    }
}

/// Serializes the parts of a response.
enum HTTPResponseHead {
    /// Fields the connection sets itself, so a response's own values for them are dropped.
    static let framingFields: Set<String> = ["content-length", "transfer-encoding", "connection"]

    static func encode(status: Int, fields: [(String, String)]) -> Data {
        var text = "HTTP/1.1 \(status) \(reason(for: status))\r\n"
        for (name, value) in fields {
            // A CR or LF in a value would end the field early and let it forge others.
            var safe = value.unicodeScalars
            safe.removeAll { $0 == "\r" || $0 == "\n" }
            text += "\(name): \(String(safe))\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    static func chunk(_ data: Data) -> Data {
        var framed = Data(String(data.count, radix: 16).utf8)
        framed.append(contentsOf: [13, 10])
        framed.append(data)
        framed.append(contentsOf: [13, 10])
        return framed
    }

    static let lastChunk = Data("0\r\n\r\n".utf8)

    static func reason(for status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 421: "Misdirected Request"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Status \(status)"
        }
    }
}
