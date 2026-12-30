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

    /// A row that scrolled away must not drop the title its recycled header now shows for another row (#975).
    @Test func recycledRowLeavesAnotherRowsLiftedTitleAlone() async throws {
        final class Page: UIViewController {
            var target: UIView?
            override var preferredFocusEnvironments: [UIFocusEnvironment] { [target].compactMap { $0 } }
        }
        let page = Page()
        let header = UIView(frame: CGRect(x: 80, y: 40, width: 400, height: 40))
        page.view.addSubview(header)
        let rows = [100.0, 600.0].map { ShelfRowCell(frame: CGRect(x: 0, y: $0, width: 1920, height: 480)) }
        for row in rows {
            page.view.addSubview(row)
            row.liftingHeader = { header }
            row.configure(kind: .poster, realCount: 1, hasSkeleton: false, contentToken: 1, initialOffset: 0)
            row.layoutIfNeeded()
        }
        let outside = UIButton(frame: CGRect(x: 160, y: 1000, width: 250, height: 60))
        page.view.addSubview(outside)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = page
        page.target = outside
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKey() }

        // Row 0 lifts the header and loses focus; row 1 then holds the same view, as a recycled header.
        for target in [rows[0], outside, rows[1]] as [UIView] {
            page.target = target
            page.setNeedsFocusUpdate()
            page.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            try #require((header.transform.ty < 0) == (target !== outside))
        }
        rows[0].prepareForReuse()
        #expect(header.transform.ty < 0)
    }
}
