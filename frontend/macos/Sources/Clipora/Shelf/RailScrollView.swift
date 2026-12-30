//
//  RailScrollView.swift
//  Clipora
//
//  Horizontal scroll view of the card rail. Horizontal gestures use AppKit's responsive scrolling
//  (momentum and rubber-banding included); vertical gestures and mouse wheels move the rail too.
//

import AppKit

final class RailScrollView: NSScrollView {
    private enum Axis { case horizontal, vertical }

    private var axis: Axis?
    private var pendingBegan: NSEvent?
    private var travel = NSSize.zero

    // Overriding scrollWheel opts out by default; horizontal events still go through super.
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    /// A gesture keeps the axis it started with, momentum included. Choosing per event would let
    /// small vertical jitter push the rail back and forth during a horizontal swipe.
    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.phase.isEmpty && event.momentumPhase.isEmpty {
            // Classic mouse wheel: every event stands alone.
            if abs(dy) > abs(dx) { scrollVertically(event) } else { super.scrollWheel(with: event) }
            return
        }
        if event.phase.contains(.mayBegin) || event.phase.contains(.began) {
            axis = nil
            pendingBegan = event
            travel = .zero
        }
        switch axis {
        case .vertical: scrollVertically(event)
        case .horizontal: super.scrollWheel(with: event)
        case nil:
            // Wait a few points before choosing: the first event of a swipe is often zero or diagonal.
            guard let began = pendingBegan else { return }
            travel.width += dx
            travel.height += dy
            guard abs(travel.width) + abs(travel.height) >= 3 else {
                // Too short to matter. AppKit never saw it begin, so it must not see it end.
                if !event.phase.isDisjoint(with: [.ended, .cancelled]) { pendingBegan = nil }
                return
            }
            pendingBegan = nil
            if abs(travel.height) > abs(travel.width) {
                axis = .vertical
                scrollVertically(by: travel.height)
            } else {
                axis = .horizontal
                // AppKit takes over the whole gesture from its first event and may track it to the
                // end inside this call, so nothing else from the waiting period is replayed.
                super.scrollWheel(with: began)
                if event !== began, !event.phase.isDisjoint(with: [.ended, .cancelled]) { super.scrollWheel(with: event) }
            }
        }
    }

    private func scrollVertically(_ event: NSEvent) {
        scrollVertically(by: event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12)
    }

    private func scrollVertically(by delta: CGFloat) {
        guard let document = documentView else { return }
        let clip = contentView
        let x = clamp(clip.bounds.minX + delta, 0, max(0, document.frame.width - clip.bounds.width))
        guard x != clip.bounds.minX else { return }
        clip.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(clip)
    }
}
