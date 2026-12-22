import AppKit
import HostCore
import ObjectiveC

/// Counts AppKit's own repeats of layout work, which no window-level pass
/// shows: a control that asks for a new size while its constraints are
/// solved starts that work again inside one call. Both methods must call
/// `super`, so one replacement on NSView sees every control, AppKit's plain
/// ones included. Each calls straight through. A plain launch never installs
/// them: only a spec, a recording or the sentry does.
@MainActor
enum LayoutCounts {
    private(set) static var installed = false
    /// The window whose nodes are changing. A view outside a host window,
    /// such as a new view, a popover's page or a list cell, counts here.
    private weak static var updating: WindowHost?

    #if HOST_TEST
    static weak var watched: NSView?
    static var watchedRequests = 0
    /// Calls from a view that belongs to no window.
    static var unowned = 0

    static func remove() {
        if installed { exchange() }
    }
    #endif

    static func install() {
        if !installed { exchange() }
    }

    static func charging(_ window: @autoclosure () -> WindowHost?, _ update: () -> Void) {
        guard installed else { return update() }
        let outer = updating
        updating = window() ?? outer
        defer { updating = outer }
        update()
    }

    private static func exchange() {
        installed.toggle()
        for (method, counting) in [
            (#selector(NSView.invalidateIntrinsicContentSize), #selector(NSView.countSizeRequest)),
            (#selector(NSView.updateConstraints), #selector(NSView.countConstraintPass)),
        ] {
            guard let original = class_getInstanceMethod(NSView.self, method),
                  let replacement = class_getInstanceMethod(NSView.self, counting) else {
                fatal("NSView does not implement \(NSStringFromSelector(method))")
            }
            method_exchangeImplementations(original, replacement)
        }
    }

    private static func add(_ op: WorkOp, _ view: NSView) {
        #if HOST_TEST
        if op == .sizeRequest, view === watched { watchedRequests += 1 }
        #endif
        let window = (view.window?.contentView as? ContentView)?.windowHost ?? updating
        #if HOST_TEST
        if window == nil { unowned += 1 }
        #endif
        window?.work[op] += 1
    }

    /// AppKit or an app's native code can call these methods off the main
    /// thread. That call goes through uncounted.
    fileprivate nonisolated static func count(_ op: WorkOp, _ view: NSView) {
        guard Thread.isMainThread else { return }
        // `MainActor.assumeIsolated` allocates its closure on every call,
        // which would show up in the work being measured.
        let onMain: @MainActor (WorkOp, NSView) -> Void = add
        unsafeBitCast(onMain, to: ((WorkOp, NSView) -> Void).self)(op, view)
    }
}

extension NSView {
    /// This view's fitting size. AppKit solves the constraints of every view
    /// below it again for each answer, so `view-measure` counts them all.
    func measuredFit(for window: WindowHost?) -> NSSize {
        if LayoutCounts.installed, let window {
            func count(_ view: NSView) -> Int64 { view.subviews.reduce(1) { $0 + count($1) } }
            window.work.viewMeasure += count(self)
        }
        return fittingSize
    }

    // Each calls itself by name, which after the exchange is AppKit's method.
    @objc fileprivate nonisolated func countSizeRequest() {
        LayoutCounts.count(.sizeRequest, self)
        countSizeRequest()
    }

    @objc fileprivate nonisolated func countConstraintPass() {
        LayoutCounts.count(.constraintPass, self)
        countConstraintPass()
    }
}
