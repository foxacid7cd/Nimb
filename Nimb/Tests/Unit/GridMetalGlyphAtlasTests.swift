// SPDX-License-Identifier: MIT

@testable import NimbRendering
import AppKit
import Testing

struct GridMetalGlyphAtlasTests {
  private let atlas: GridMetalGlyphAtlas

  init() throws {
    atlas = try GridMetalGlyphAtlas(renderer: #require(GridMetalRenderer.shared), scale: 1, size: 64)
  }

  @Test func `the page unused the longest goes once there are too many`() throws {
    let pages = try (0 ..< 4).map { try draw($0) }
    #expect(Set(pages).count == 4)
    #expect(try draw(0) == pages[0])

    _ = try draw(4)

    #expect(atlas.usePages([pages[0], pages[2], pages[3]]))
    #expect(!atlas.usePages([pages[1]]))
    let redrawn = try draw(1)
    #expect(!pages.contains(redrawn))
    #expect(try draw(1) == redrawn)
  }

  @Test func `a frame keeps every page it draws from`() throws {
    atlas.beginFrame()
    let entries = try (0 ..< 6).map { try #require(atlas.cellEntry(for: 0x2588, width: 60 - $0, height: 60)) }
    let textures = try #require(atlas.finishFrame())
    #expect(Set(textures.keys) == Set(entries.map { Int($0.page) }))
    #expect(textures.count == 6)
  }

  @Test func `a glyph larger than a page is left out`() {
    atlas.beginFrame()
    #expect(atlas.cellEntry(for: 0x2588, width: 65, height: 10) == nil)
    #expect(atlas.cellEntry(for: 0x2588, width: 0, height: 10) == nil)
  }

  @Test func `equal fonts share their glyphs`() throws {
    let font = try #require(NSFont(name: "Menlo", size: 13))
    let same = try #require(NSFont(name: "Menlo", size: 13))
    let larger = try #require(NSFont(name: "Menlo", size: 14))
    #expect(atlas.fontID(for: font) == atlas.fontID(for: same))
    #expect(atlas.fontID(for: font) != atlas.fontID(for: larger))
    #expect(atlas.fontID(for: font) != atlas.fontID(for: font, isThinStrokes: true))
  }

  /// Draws a frame of one glyph that takes a page of its own, and gives that page.
  private func draw(_ glyph: Int) throws -> Int {
    atlas.beginFrame()
    let entry = try #require(atlas.cellEntry(for: 0x2588, width: 60 - glyph, height: 60))
    _ = try #require(atlas.finishFrame())
    return Int(entry.page)
  }
}
