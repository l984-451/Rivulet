// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Testing
import UIKit
@testable import Rivulet

@MainActor
struct ShelfRowGeometryTests {
    @Test(arguments: [false, true], [false, true])
    func preparesViewportWithoutLateWidthRepair(initiallySized: Bool, hasHeader: Bool) throws {
        let height = MediaRowMetrics.posterHeight + MediaRowMetrics.focusGrowthPadding
            + (hasHeader ? ShelfRowCell.headerHeight : 0)
        let row = ShelfRowCell(frame: CGRect(x: 0, y: 0, width: initiallySized ? 1920 : 0, height: height))
        row.headerTitle = hasHeader ? "Related" : nil
        let inner = try #require(row.rowCollectionView)
        var requests: [Int] = []
        row.cellProvider = { collection, path in
            requests.append(path.item)
            return collection.dequeueReusableCell(withReuseIdentifier: PosterCell.reuseID, for: path)
        }
        row.configure(kind: .poster, realCount: 20, hasSkeleton: false,
                      contentToken: 1, initialOffset: 0, panelOvershoot: (left: hasHeader ? 30 : 0, right: 0))
        #expect(abs(inner.bounds.width - row.contentView.bounds.width) < 0.01)
        let initiallyPrepared = requests
        row.bounds.size.width = 1920
        row.setNeedsLayout()
        row.layoutIfNeeded()
        #expect(abs(inner.bounds.width - row.contentView.bounds.width) < 0.01)
        if initiallySized {
            #expect(requests == initiallyPrepared)
        }
        let prepared = requests
        row.layoutIfNeeded()
        inner.layoutIfNeeded()
        #expect(requests == prepared)
        #expect(inner.indexPathsForVisibleItems.count > 1)
        #expect(abs(inner.frame.minY - (hasHeader ? ShelfRowCell.headerHeight : 0)) < 0.01)

        row.prepareForReuse()
        row.configure(kind: .poster, realCount: 20, hasSkeleton: false,
                      contentToken: 2, initialOffset: 600,
                      panelOvershoot: (left: hasHeader ? 30 : 0, right: 0))
        #expect(inner.contentOffset.x == 600)
        row.bounds.size.width = 1280
        row.setNeedsLayout()
        row.layoutIfNeeded()
        #expect(abs(inner.bounds.width - row.contentView.bounds.width) < 0.01)
        #expect(inner.contentOffset.x == 600)
    }

    @Test func inlineTitleFollowsFocusOutOfAndBackIntoShelf() async throws {
        final class Page: UIViewController {
            var target: UIView?
            override var preferredFocusEnvironments: [UIFocusEnvironment] { [target].compactMap { $0 } }
        }
        let page = Page()
        let row = ShelfRowCell(frame: CGRect(x: 0, y: 100, width: 1920, height: 540))
        page.view.addSubview(row)
        row.headerTitle = "Related"
        row.configure(kind: .poster, realCount: 1, hasSkeleton: false, contentToken: 1, initialOffset: 0,
                      panelOvershoot: (left: 80, right: 0), captionHeight: MediaRowMetrics.posterCaptionSpace)
        let title = try #require(row.contentView.subviews.compactMap { $0 as? UILabel }.first)
        let outside = UIButton(frame: CGRect(x: 160, y: 800, width: 250, height: 100))
        page.view.addSubview(outside)
        page.target = outside
        row.layoutIfNeeded()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKey() }

        for destination in [outside, row, outside, row] {
            page.target = destination
            page.setNeedsFocusUpdate()
            page.updateFocusIfNeeded()
            let expectedY = destination === row ? -ShelfRowCell.TileKind.poster.focusRise : 0
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                let focused = destination === row ? row.focusedItemIndex() == 0 : outside.isFocused
                if focused && title.transform.ty == expectedY { break }
                try #require(ContinuousClock.now < deadline, "Expected focus on \(destination) and title offset \(expectedY)")
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    @Test func detachedHeaderRechecksOverlapAndResetsWithoutLayout() throws {
        let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let header = HubHeaderView(frame: CGRect(x: 800, y: 60, width: 900, height: 40))
        header.configure(title: "Recently Added", style: .swiftUIInfiniteRow)
        let text = try #require(header.subviews.compactMap { $0 as? UIStackView }.first)
        let tile = CGRect(x: 800, y: 100, width: 260, height: 400)
        let target = ShelfHeaderLift.Target(frame: tile, rise: 12)
        for reset in [nil, ShelfHeaderLift.Target(frame: tile, rise: 0)] {
            header.applyShelfLift(target, in: collection)
            #expect(text.transform.ty == -12)
            header.applyShelfLift(.init(frame: tile, rise: 16), in: collection)
            #expect(text.transform.ty == -16)
            header.setNeedsLayout()
            header.applyShelfLift(reset, in: collection)
            #expect(text.transform.isIdentity)
            #expect(header.layer.needsLayout())
        }
    }

    @Test(arguments: [nil, "old", "new"] as [String?])
    func recyclingShelfClearsOnlyItsOwnHeaderLift(replacementSection: String?) throws {
        let kind = ShelfRowCell.TileKind.poster
        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                          collectionViewLayout: UICollectionViewFlowLayout())
        let oldRow = ShelfRowCell(frame: CGRect(x: 0, y: 100, width: 1920, height: 400))
        let newRow = ShelfRowCell(frame: CGRect(x: 0, y: 600, width: 1920, height: 400))
        collection.addSubview(oldRow)
        collection.addSubview(newRow)
        let header = HubHeaderView(frame: CGRect(x: 80, y: 60, width: 1760, height: 40))
        header.configure(title: "Recently Added", style: .swiftUIInfiniteRow)
        let text = try #require(header.subviews.compactMap { $0 as? UIStackView }.first)
        let target = ShelfHeaderLift.Target(frame: CGRect(x: 80, y: 0, width: kind.tileWidth, height: 400),
                                            rise: kind.focusRise)
        var lift = ShelfHeaderLift.State<String>()
        oldRow.onHeaderFocusChanged = { row, target, coordinator in
            lift.update(section: "old", row: row, target: target, in: collection, with: coordinator) { _ in header }
        }
        lift.update(section: "old", row: oldRow, target: target, in: collection) { _ in header }
        #expect(text.transform.ty == -kind.focusRise)

        guard let replacementSection else {
            oldRow.prepareForReuse()
            #expect(text.transform.isIdentity)
            lift.display(header, section: "old", in: collection)
            #expect(text.transform.isIdentity)
            return
        }

        header.prepareForReuse()
        header.frame.origin.y = 560
        lift.update(section: replacementSection, row: newRow, target: target, in: collection) { _ in nil }
        lift.display(header, section: replacementSection, in: collection)
        #expect(text.transform.ty == -kind.focusRise)

        oldRow.prepareForReuse()
        #expect(text.transform.ty == -kind.focusRise)

        lift.update(section: replacementSection, row: newRow, target: nil, in: collection) { _ in header }
        #expect(text.transform.isIdentity)
    }
}
