import Foundation
@testable import Presto
import Testing

@Suite("ShortcutOutputParser")
struct ShortcutOutputParserTests {
    @Test("Parses JSON dictionary output and normalizes music:// URL")
    func parsesJSONDictionary() throws {
        let payload = """
        {
          "title": "Daftendirekt",
          "artist": "Daft Punk",
          "appleMusicURL": "music://music.apple.com/us/album/daftendirekt/696884422?i=696884425",
          "shazamID": 123456
        }
        """
        let song = try #require(ShortcutOutputParser.parse(Data(payload.utf8)))
        #expect(song.title == "Daftendirekt")
        #expect(song.artist == "Daft Punk")
        #expect(song.shazamID == "123456")
        #expect(song.appleMusicURL?.scheme == "https")
        #expect(song.webURL == song.appleMusicURL)
    }

    @Test("Parses binary property list output")
    func parsesBinaryPlist() throws {
        let dict: [String: Any] = [
            "name": "Around the World",
            "artist": "Daft Punk",
            "url": "https://www.shazam.com/track/123"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        let song = try #require(ShortcutOutputParser.parse(data))
        #expect(song.title == "Around the World")
        #expect(song.artist == "Daft Punk")
        #expect(song.webURL?.absoluteString == "https://www.shazam.com/track/123")
    }

    @Test("Parses labeled text output from signed Presto shortcut")
    func parsesLabeledLines() throws {
        let output = """
        title: Instant Crush
        artist: Daft Punk
        appleMusicURL: https://music.apple.com/us/song/instant-crush/617154241
        webURL: https://www.shazam.com/track/999
        shazamID: 999
        """
        let song = try #require(ShortcutOutputParser.parse(Data(output.utf8)))
        #expect(song.title == "Instant Crush")
        #expect(song.artist == "Daft Punk")
        #expect(song.shazamID == "999")
        #expect(song.appleMusicURL?.host == "music.apple.com")
        #expect(song.webURL?.host == "www.shazam.com")
    }

    @Test("Treats empty labeled template headers as no match")
    func emptyLabeledLinesReturnNil() {
        let output = """
        title:
        artist:
        appleMusicURL:
        webURL:
        shazamID:
        """
        #expect(ShortcutOutputParser.parse(Data(output.utf8)) == nil)
    }

    @Test("Parses plain-text separators and rejects null sentinels")
    func parsesPlainTextFormats() throws {
        let dash = try #require(ShortcutOutputParser.parse(Data("Veridis Quo — Daft Punk".utf8)))
        #expect(dash.title == "Veridis Quo")
        #expect(dash.artist == "Daft Punk")

        let twoLines = try #require(ShortcutOutputParser.parse(Data("Voyager\nDaft Punk\nhttps://music.apple.com/us/song/1".utf8)))
        #expect(twoLines.title == "Voyager")
        #expect(twoLines.artist == "Daft Punk")
        #expect(twoLines.appleMusicURL?.host == "music.apple.com")

        #expect(ShortcutOutputParser.parse(Data("null".utf8)) == nil)
        #expect(ShortcutOutputParser.parse(Data("(null)".utf8)) == nil)
        #expect(ShortcutOutputParser.parse(Data("none".utf8)) == nil)
        #expect(ShortcutOutputParser.parse(Data()) == nil)
    }

    @Test("Classifies stderr with smart and straight apostrophes")
    func classifiesStderrFailures() {
        #expect(
            ShortcutOutputParser.classifyFailure(stderr: "Error: Couldn\u{2019}t find shortcut \"Presto Recognize\".", exitStatus: 1)
                == .shortcutNotInstalled
        )
        #expect(
            ShortcutOutputParser.classifyFailure(stderr: "Shortcuts didn't recognise any music.", exitStatus: 1)
                == .noMatch
        )
        #expect(
            ShortcutOutputParser.classifyFailure(stderr: "Shazam didn\u{2019}t recognize media.", exitStatus: 1)
                == .noMatch
        )
        #expect(
            ShortcutOutputParser.classifyFailure(stderr: "", exitStatus: 42)
                == .executionFailed("Shortcuts exited with status 42.")
        )
    }

    @Test("Generates valid binary shortcut plist and sanitizes file stems")
    func installerPlistAndStemSanitization() throws {
        let plistData = try ShortcutInstaller.makeRecognizeMusicShortcutPlist()
        let decoded = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        let actions = try #require(decoded?["WFWorkflowActions"] as? [[String: Any]])
        #expect(actions.count == 4)
        #expect(actions.first?["WFWorkflowActionIdentifier"] as? String == "is.workflow.actions.shazamMedia")

        #expect(ShortcutInstaller.sanitizedFileStem(from: "My/Bad:Name\n") == "My Bad Name")
        #expect(ShortcutInstaller.sanitizedFileStem(from: "   ") == RecognitionProvider.defaultShortcutName)
    }
}
