import SwiftUI

#if os(macOS)
import AppKit
#endif

enum ProjectLinks {
    static let repository = URL(string: "https://github.com/ajevans99/Tablet")!
    static let website = URL(string: "https://ajevans.dev/tablet/")!
    static let support = URL(string: "https://ajevans.dev/tablet/support/")!
    static let privacyPolicy = URL(string: "https://ajevans.dev/tablet/privacy/")!
    static let help = URL(string: "https://github.com/ajevans99/Tablet#readme")!
    static let keyboardShortcuts = URL(string: "https://github.com/ajevans99/Tablet#keyboard-shortcuts")!
    static let releases = URL(string: "https://github.com/ajevans99/Tablet/releases")!
    static let newIssue = URL(string: "https://github.com/ajevans99/Tablet/issues/new/choose")!
    static let license = URL(string: "https://github.com/ajevans99/Tablet/blob/main/LICENSE")!
}

#if os(macOS)
/// Tablet > About Tablet and the Help menu.
struct AboutAndHelpCommands: Commands {
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Tablet") { AboutPanel.show() }
        }
        CommandGroup(replacing: .help) {
            Button("Tablet Help") { openURL(ProjectLinks.help) }
                .keyboardShortcut("?")
            Button("Keyboard Shortcuts") { openURL(ProjectLinks.keyboardShortcuts) }
            Divider()
            Button("Release Notes") { openURL(ProjectLinks.releases) }
            Button("Get Support") { openURL(ProjectLinks.support) }
            Button("Report an Issue…") { openURL(ProjectLinks.newIssue) }
            Button("Privacy Policy") { openURL(ProjectLinks.privacyPolicy) }
            Button("Tablet on GitHub") { openURL(ProjectLinks.repository) }
        }
    }
}

/// The standard About panel, with credits that link to the project and carry the licenses of
/// the code Tablet ships. The MIT License asks for its notice to go with every copy.
@MainActor enum AboutPanel {
    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }

    private static var credits: NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 6
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]
        let small: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: center,
        ]
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]

        let text = NSMutableAttributedString()
        func append(_ string: String, _ attributes: [NSAttributedString.Key: Any], link: URL? = nil) {
            var attributes = attributes
            if let link { attributes[.link] = link }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        append("A native SQLite browser for the Mac.\n", body)
        append("Open source under the ", body)
        append("MIT License", body, link: ProjectLinks.license)
        append(" on ", body)
        append("GitHub", body, link: ProjectLinks.repository)
        append(".\n\n", body)
        append("Acknowledgements\n", heading)
        for acknowledgement in Acknowledgement.all {
            append(acknowledgement.name, heading, link: acknowledgement.url)
            append("\n\(acknowledgement.license)\n\n", small)
        }
        return text
    }
}

#endif

/// Third-party code built into Tablet. SQLite itself is the copy that ships with the system.
struct Acknowledgement {
    var name: String
    var url: URL
    var license: String

    static let all: [Acknowledgement] = {
        let grdb = Acknowledgement(
            name: "GRDB.swift",
            url: URL(string: "https://github.com/groue/GRDB.swift")!,
            license: "Copyright (C) 2015-2025 Gwendal Roué\n\n" + mit
        )
        let telemetryDeck = Acknowledgement(
            name: "TelemetryDeck Swift SDK",
            url: URL(string: "https://github.com/TelemetryDeck/SwiftSDK")!,
            license: "Copyright (c) 2020 Daniel Jilg. Released under the MIT License."
        )
        #if os(macOS)
        // The MCP server, and what it's built on, is only in the Mac app. When a dependency
        // changes, check what's linked: Tablet.LinkFileList in the build folder lists it.
        return [
            grdb,
            telemetryDeck,
            Acknowledgement(
                name: "MCP Swift SDK",
                url: URL(string: "https://github.com/modelcontextprotocol/swift-sdk")!,
                license: """
                    Copyright (c) 2024-2025 Model Context Protocol a Series of LF Projects, LLC.

                    Licensed in part under the Apache License, Version 2.0 (below), and in part under the MIT License:


                    """ + mit
            ),
            Acknowledgement(
                name: "Yams",
                url: URL(string: "https://github.com/jpsim/Yams")!,
                license: "Copyright (c) 2016 JP Simard.\n\n" + mit
            ),
            Acknowledgement(
                name: "Swift Crypto, SwiftLog, and Swift System",
                url: URL(string: "https://github.com/apple/swift-crypto")!,
                license: """
                    Copyright 2019 The SwiftCrypto Project
                    Copyright 2018, 2019 The SwiftLog Project
                    Copyright 2020 Apple Inc. and the Swift System project authors

                    SwiftCrypto and SwiftLog contain code derived from SwiftNIO (https://github.com/apple/swift-nio). Licensed under the Apache License, Version 2.0:


                    """ + apache
            ),
        ]
        #else
        return [grdb, telemetryDeck]
        #endif
    }()

    private static let mit = """
        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """

    #if os(macOS)
    private static var apache: String {
        guard let url = Bundle.main.url(forResource: "Apache-2.0", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "https://www.apache.org/licenses/LICENSE-2.0" }
        return text
    }
    #endif
}
