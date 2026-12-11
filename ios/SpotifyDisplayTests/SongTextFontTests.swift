import XCTest
import UIKit
@testable import SpotifyDisplay

/// Song details font choice (2026-12-11): every face lays out every alignment, and changing the face changes the
/// words drawn (so the layout caches, keyed by face, never hand back the old face).
@MainActor
final class SongTextFontTests: XCTestCase {
    private let title = "A Rather Long Song Title That Has To Wrap Over Lines"
    private let artist = "Somebody & The Others"

    func testEveryFaceLaysOutEveryAlignment() {
        for font in SongTextFont.allCases {
            for align in SongTextAlign.allCases {
                for screen in [false, true] {
                    let l = SongTextRenderer.make(title: title, artist: artist, screen: screen, align: align, font: font)
                    XCTAssertNotNil(l, "\(font) \(align) screen=\(screen)")
                    if let l { XCTAssertGreaterThan(l.rows, 0) }
                }
            }
        }
    }

    func testFaceChangesTheWords() {
        let plain = SongTextRenderer.make(title: title, artist: artist, font: .standard)
        let serif = SongTextRenderer.make(title: title, artist: artist, font: .serif)
        XCTAssertNotNil(plain)
        XCTAssertNotEqual(plain?.mask, serif?.mask)
        // The default is still the default: making with no font argument after a serif one draws the system face.
        XCTAssertEqual(SongTextRenderer.make(title: title, artist: artist)?.mask, plain?.mask)
    }

    func testEveryFaceHasAFont() {
        for font in SongTextFont.allCases {
            XCTAssertEqual(font.font(20, bold: true).pointSize, 20, accuracy: 0.01, "\(font)")
            XCTAssertFalse(font.title.isEmpty)
        }
    }
}
