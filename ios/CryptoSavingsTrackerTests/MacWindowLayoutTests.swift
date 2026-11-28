#if os(macOS)
import AppKit
import SwiftData
import SwiftUI
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class MacWindowLayoutTests: XCTestCase {
    // Balance refresh tasks can outlive the host window.
    private static let store = Result { try TestContainer.create() }

    func testGoalDetailsUseTheSpaceBesideTheGoalsList() async throws {
        let container = try Self.store.get()
        container.mainContext.insert(TestDataFactory.createSampleGoal(name: "Layout goal"))
        try container.mainContext.save()

        let host = NSHostingController(rootView: MacOSContentView().modelContainer(container))
        let window = NSWindow(contentViewController: host)
        window.styleMask.insert(.resizable)
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func listsFromLeadingEdge() -> [NSTableView] {
            let tables = window.contentView.map { descendants(of: $0, matching: NSTableView.self) } ?? []
            return tables.sorted {
                $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
            }
        }
        let sidebar = try await waitFor { listsFromLeadingEdge().first }
        sidebar.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let lists = try await waitFor {
            let lists = listsFromLeadingEdge()
            return lists.count == 3 && lists[2].numberOfRows > 1 ? lists : nil
        }
        let goalList = try XCTUnwrap(lists[1].enclosingScrollView)
        let detail = lists[2]
        let detailList = try XCTUnwrap(detail.enclosingScrollView)

        for width: CGFloat in [1100, 850, 1440] {
            window.setContentSize(NSSize(width: width, height: 700))
            _ = try await waitFor {
                abs(detailList.convert(detailList.bounds, to: nil).maxX - width) < 2 ? true : nil
            }
            let firstRow = try XCTUnwrap(detail.view(atColumn: 0, row: 1, makeIfNecessary: false))
            let goalFrame = goalList.convert(goalList.bounds, to: nil)
            let rowFrame = firstRow.convert(firstRow.bounds, to: nil)
            let leadingInset = rowFrame.minX - goalFrame.maxX
            let trailingInset = width - rowFrame.maxX
            XCTContext.runActivity(named: "Window \(width) pt, detail insets \(leadingInset) / \(trailingInset) pt") { _ in
                XCTAssertLessThan(abs(leadingInset), 44, "Goal details should start beside the goals list")
                XCTAssertLessThan(abs(trailingInset), 44, "Goal details should reach the trailing inset")
            }
        }
    }

    func testPlanningFitsBudgetControlsAndGoalsWhenResizing() async throws {
        let container = try Self.store.get()
        let planning = MacOSPlanningView(
            viewModel: MonthlyPlanningViewModel(modelContext: container.mainContext),
            staleDrafts: [],
            goalNamesByID: [:],
            onAddGoal: nil
        )
        let host = NSHostingController(rootView: planning.modelContainer(container))
        let window = NSWindow(contentViewController: host)
        window.styleMask.insert(.resizable)
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        for (width, expectedPanes): (CGFloat, Int) in [(900, 2), (480, 1), (900, 2)] {
            window.setContentSize(NSSize(width: width, height: 600))
            let panes = try await waitFor {
                let panes = self.descendants(of: host.view, matching: NSScrollView.self)
                return panes.count == expectedPanes ? panes : nil
            }
            for pane in panes {
                let frame = pane.convert(pane.bounds, to: nil)
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, width)
            }
        }
    }

    private func descendants<T: NSView>(of view: NSView, matching type: T.Type) -> [T] {
        if let match = view as? T { return [match] }
        return view.subviews.flatMap { descendants(of: $0, matching: type) }
    }

    private func waitFor<T>(_ lookup: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let value = lookup() { return value }
            try await Task.sleep(for: .milliseconds(30))
        }
        return try XCTUnwrap(lookup())
    }
}
#endif
