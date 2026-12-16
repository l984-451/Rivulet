// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit
import XCTest
@testable import Rivulet

/// The Now Playing pill under the profile row scrolls a title too long for it while the sidebar is open.
@MainActor
final class SidebarNowPlayingMarqueeTests: XCTestCase {
    private func pill(title: String) -> (UIWindow, ShellSidebarNowPlayingCell) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let cell = ShellSidebarNowPlayingCell(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        window.addSubview(cell)
        window.isHidden = false
        let track = SidebarNowPlaying(title: title, artist: "An Artist With A Long Name", isPlaying: true)
        cell.configure(item: ShellSidebarItem(tab: .nowPlaying, title: track.line, icon: "music.note", nowPlaying: track))
        return (window, cell)
    }

    private func scrolledOffset(in view: UIView) -> CGFloat {
        view.subviews.map { min($0.transform.tx, scrolledOffset(in: $0)) }.min() ?? 0
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The sidebar lays its cells out every frame while music plays (seen on device):
    /// a layout pass must not snap the title back to the start.
    private func relayout(_ view: UIView) {
        func mark(_ v: UIView) { v.setNeedsLayout(); v.subviews.forEach(mark) }
        mark(view)
        view.layoutIfNeeded()
    }

    func test_longTitle_scrollsWhileOpen() {
        let (window, cell) = pill(title: "A Very Long Song Title That Cannot Possibly Fit In The Pill")
        cell.setScrolling(true)
        cell.layoutIfNeeded()
        wait(3)
        relayout(cell)
        XCTAssertLessThan(scrolledOffset(in: cell), -1, "the title moves after the start-of-lap pause")
        _ = window
    }

    func test_newTrack_startsAtTheBeginning() {
        let (window, cell) = pill(title: "A Very Long Song Title That Cannot Possibly Fit In The Pill")
        cell.setScrolling(true)
        cell.layoutIfNeeded()
        wait(3)
        let next = SidebarNowPlaying(title: "Another Very Long Song Title That Does Not Fit Either",
                                     artist: "Someone Else Entirely", isPlaying: true)
        cell.configure(item: ShellSidebarItem(tab: .nowPlaying, title: next.line, icon: "music.note", nowPlaying: next))
        relayout(cell)
        XCTAssertEqual(scrolledOffset(in: cell), 0, "a new title starts with the pause at the start")
        _ = window
    }

    func test_longTitle_staysStillWhileClosed() {
        let (window, cell) = pill(title: "A Very Long Song Title That Cannot Possibly Fit In The Pill")
        cell.setScrolling(false)
        cell.layoutIfNeeded()
        wait(3)
        XCTAssertEqual(scrolledOffset(in: cell), 0)
        _ = window
    }

    /// The sidebar as the shell drives it: collapsed at launch, music starts, then it opens.
    func test_sidebar_scrollsThePillOnceOpened() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let sidebar = ShellSidebarViewController()
        sidebar.embedded = true
        window.rootViewController = sidebar
        window.isHidden = false
        sidebar.loadViewIfNeeded()
        sidebar.view.layoutIfNeeded()
        sidebar.setExpanded(false, animated: false)
        let track = SidebarNowPlaying(title: "A Very Long Song Title That Cannot Possibly Fit In The Pill",
                                      artist: "An Artist With A Long Name", isPlaying: true)
        let sections = ShellSidebarModel.sections(libraries: [], liveTVSources: [], combineLiveTV: false,
                                                  showDiscover: false, showWatchlist: false,
                                                  profileName: "Rune", nowPlaying: track)
        sidebar.setSections(sections)
        wait(0.2)
        sidebar.setExpanded(true, animated: true)
        wait(3.5)
        func find(_ v: UIView) -> ShellSidebarNowPlayingCell? {
            if let c = v as? ShellSidebarNowPlayingCell { return c }
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        let cell = try XCTUnwrap(find(sidebar.view))
        relayout(cell)
        XCTAssertLessThan(scrolledOffset(in: cell), -1, "the title moves once the sidebar is open")
    }

    /// While music plays, Now Playing stays at the top of the open sidebar and the rows
    /// scroll under it, so it is never cut or scrolled away.
    func test_sidebar_keepsNowPlayingAtTheTopWhileTheRowsScroll() throws {
        let track = SidebarNowPlaying(title: "A Song", artist: "An Artist", isPlaying: true)
        let sections = ShellSidebarModel.sections(libraries: [], liveTVSources: [], combineLiveTV: false,
                                                  showDiscover: true, showWatchlist: true, showFavorites: true,
                                                  profileName: "Rune", nowPlaying: track)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 600))
        let sidebar = ShellSidebarViewController()
        sidebar.embedded = true
        window.rootViewController = sidebar
        window.isHidden = false
        sidebar.loadViewIfNeeded()
        sidebar.setSections(sections)
        sidebar.view.layoutIfNeeded()
        let lists = sidebar.view.subviews(of: UICollectionView.self)
        let rows = try XCTUnwrap(lists.first { $0.isScrollEnabled })
        rows.layoutIfNeeded()
        XCTAssertFalse(rows.subviews(of: ShellSidebarNowPlayingCell.self).contains { !$0.isHidden },
                       "the scrolling rows don't hold Now Playing")
        let pill = try XCTUnwrap(sidebar.view.subviews(of: ShellSidebarNowPlayingCell.self).first)
        let before = pill.convert(pill.bounds, to: window)

        XCTAssertGreaterThan(rows.contentSize.height, rows.bounds.height, "the rows scroll at this height")
        assertWholeRowsOnly(rows, "at the top")

        // Scroll to the end the way a focus move does: the delegate picks where it rests.
        var target = CGPoint(x: 0, y: rows.contentSize.height - rows.bounds.height)
        withUnsafeMutablePointer(to: &target) {
            rows.delegate?.scrollViewWillEndDragging?(rows, withVelocity: .zero, targetContentOffset: $0)
        }
        rows.setContentOffset(target, animated: false)
        sidebar.view.layoutIfNeeded()
        assertWholeRowsOnly(rows, "at the end")
        XCTAssertEqual(rows.bounds.maxY, rows.contentSize.height, accuracy: 0.5, "the last row shows whole")

        XCTAssertEqual(pill.convert(pill.bounds, to: window), before)
        XCTAssertEqual(pill.contentView.alpha, 1)
        XCTAssertLessThanOrEqual(before.maxY, rows.convert(rows.bounds, to: window).minY,
                                 "Now Playing sits above the rows, not over them")
        window.isHidden = true
    }

    /// Opening on the last row with Now Playing pinned and more rows than fit shows that row
    /// whole, so focus can land on it.
    func test_sidebar_opensOnTheLastRowWithItWhole() throws {
        let track = SidebarNowPlaying(title: "A Song", artist: "An Artist", isPlaying: true)
        let sections = ShellSidebarModel.sections(libraries: [], liveTVSources: [], combineLiveTV: false,
                                                  showDiscover: true, showWatchlist: true, showFavorites: true,
                                                  profileName: "Rune", nowPlaying: track)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 600))
        let sidebar = ShellSidebarViewController()
        sidebar.embedded = true
        window.rootViewController = sidebar
        window.isHidden = false
        sidebar.loadViewIfNeeded()
        sidebar.setSections(sections)
        sidebar.view.layoutIfNeeded()
        sidebar.setExpanded(false, animated: false)
        sidebar.setExpanded(true, animated: false, aimAt: .settings)
        sidebar.view.layoutIfNeeded()
        let rows = try XCTUnwrap(sidebar.view.subviews(of: UICollectionView.self).first { $0.isScrollEnabled })
        rows.layoutIfNeeded()
        XCTAssertGreaterThan(rows.contentSize.height, rows.bounds.height, "the rows scroll at this height")

        let section = try XCTUnwrap(sections.firstIndex { $0.items.contains { $0.tab == .settings } })
        let item = try XCTUnwrap(sections[section].items.firstIndex { $0.tab == .settings })
        let settings = try XCTUnwrap(rows.collectionViewLayout.layoutAttributesForItem(at: IndexPath(item: item, section: section))?.frame)
        XCTAssertGreaterThanOrEqual(settings.minY, rows.bounds.minY - 0.5, "Settings isn't under Now Playing")
        XCTAssertLessThanOrEqual(settings.maxY, rows.bounds.maxY + 0.5, "Settings isn't cut at the bottom")
        assertWholeRowsOnly(rows, "opened on Settings")
        window.isHidden = true
    }
}

/// Both edges of the visible rows are seams: a row or header starts at the top and one ends at the bottom.
@MainActor
private func assertWholeRowsOnly(_ rows: UICollectionView, _ place: String, line: UInt = #line) {
    let frames = (rows.collectionViewLayout.layoutAttributesForElements(
        in: CGRect(origin: .zero, size: rows.contentSize)) ?? []).map(\.frame)
    let bounds = rows.bounds
    XCTAssertTrue(frames.contains { abs($0.minY - bounds.minY) < 0.5 }, "a row starts at the top \(place)", line: line)
    XCTAssertTrue(frames.contains { abs($0.maxY - bounds.maxY) < 0.5 }, "a row ends at the bottom \(place)", line: line)
    XCTAssertFalse(frames.contains { $0.minY < bounds.maxY - 0.5 && $0.maxY > bounds.maxY + 0.5 },
                   "no row is cut at the bottom \(place)", line: line)
}

private extension UIView {
    func subviews<T: UIView>(of type: T.Type) -> [T] {
        subviews.flatMap { sub -> [T] in ((sub as? T).map { [$0] } ?? []) + sub.subviews(of: type) }
    }
}
