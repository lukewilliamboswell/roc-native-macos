import AppKit
import HostCore

/// A scene's text and ordered read-only regions, reconciled after the host
/// has applied every attribute in a command batch.
@MainActor
struct SurfaceAccessibility {
    private struct Region {
        // Swift String equality normalizes Unicode. Region keys are wire bytes.
        let key: [UInt8]
        let label: String
        let value: String?
        let area: NSRect

        static func decode(_ wire: String) -> [Region] {
            guard !wire.isEmpty else { return [] }
            let rows = wire.utf8.split(separator: 10, omittingEmptySubsequences: false)
            guard rows.count <= 1024 else { fatal("surface has \(rows.count) regions, at most 1024 are supported") }
            var keys = Set<[UInt8]>()
            return rows.map { row in
                let fields = row.split(separator: 9, omittingEmptySubsequences: false)
                guard fields.count == 4 else { fatal("surface region needs a key, label, value and area") }
                let key = unescape(fields[0])
                guard !key.isEmpty else { fatal("surface region key is empty") }
                let name = String(decoding: key, as: UTF8.self)
                guard keys.insert(key).inserted else { fatal("duplicate surface region key \(name)") }
                let label = String(decoding: unescape(fields[1]), as: UTF8.self)
                let value: String?
                if fields[2].isEmpty {
                    value = nil
                } else {
                    guard fields[2].first == 61 else { fatal("region \(name) value needs an '=' prefix") }
                    value = String(decoding: unescape(fields[2].dropFirst()), as: UTF8.self)
                }
                let numbers = fields[3].split(separator: 32)
                guard numbers.count == 4,
                      let x = Double(String(decoding: numbers[0], as: UTF8.self)),
                      let y = Double(String(decoding: numbers[1], as: UTF8.self)),
                      let w = Double(String(decoding: numbers[2], as: UTF8.self)),
                      let h = Double(String(decoding: numbers[3], as: UTF8.self)) else {
                    fatal("region \(name) needs four area numbers")
                }
                guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w >= 0, h >= 0 else {
                    fatal("region \(name) has invalid area (\(x), \(y), \(w), \(h))")
                }
                return Region(key: key, label: label, value: value, area: NSRect(x: x, y: y, width: w, height: h))
            }
        }

        private static func unescape(_ field: Substring.UTF8View) -> [UInt8] {
            var bytes: [UInt8] = []
            var rest = field.makeIterator()
            while let byte = rest.next() {
                if byte != 92 {
                    bytes.append(byte)
                    continue
                }
                switch rest.next() {
                case 92: bytes.append(92)
                case 116: bytes.append(9)
                case 110: bytes.append(10)
                case 114: bytes.append(13)
                default: fatal("surface region contains an invalid escape")
                }
            }
            return bytes
        }
    }

    private var label = ""
    var pendingDetails: String?
    var pendingRegions: String?
    private var order: [[UInt8]] = []
    private var regions: [[UInt8]: (region: Region, element: SurfaceRegionElement)] = [:]

    var count: Int { order.count }

    mutating func reconcile(in surface: DrawingSurface) -> Bool {
        let decorative = surface.label.isEmpty
        guard !decorative || (pendingRegions?.isEmpty ?? order.isEmpty) else {
            fatal("decorative surface cannot declare regions")
        }
        let next = pendingRegions.map(Region.decode)

        var layoutChanged = !surface.label.utf8.elementsEqual(label.utf8)
        if layoutChanged {
            label = surface.label
            surface.setAccessibilityLabel(decorative ? nil : label)
            surface.setAccessibilityElement(!decorative)
        }
        if let details = pendingDetails {
            pendingDetails = nil
            surface.setDescriptionDetails(details.isEmpty ? nil : details)
        }

        if let next {
            pendingRegions = nil
            let keys = next.map(\.key)
            let orderChanged = keys != order
            if order.isEmpty != keys.isEmpty { surface.setAccessibilityRole(keys.isEmpty ? .image : .group) }

            var updated: [[UInt8]: (region: Region, element: SurfaceRegionElement)] = [:]
            for region in next {
                let element: SurfaceRegionElement
                if let old = regions[region.key] {
                    element = old.element
                    if !old.region.label.utf8.elementsEqual(region.label.utf8) {
                        element.setAccessibilityLabel(region.label)
                        layoutChanged = true
                    }
                    if !Self.sameText(old.region.value, region.value) { element.setAccessibilityValue(region.value) }
                    if old.region.area != region.area { layoutChanged = true }
                } else {
                    element = SurfaceRegionElement.element(
                        withRole: .image, frame: .zero, label: region.label, parent: surface
                    ) as! SurfaceRegionElement
                    element.setAccessibilityEnabled(true)
                    element.setAccessibilityValue(region.value)
                }
                updated[region.key] = (region, element)
            }
            if orderChanged {
                for (key, old) in regions where updated[key] == nil { old.element.setAccessibilityParent(nil) }
                surface.setAccessibilityChildren(keys.isEmpty ? nil : keys.compactMap { updated[$0]?.element })
                order = keys
                layoutChanged = true
            }
            regions = updated
        }
        return updateFrames(in: surface) || layoutChanged
    }

    /// Parent-space frames are relative to the bottom-left corner even when
    /// AppKit draws the scene from the top-left.
    @discardableResult
    func updateFrames(in surface: DrawingSurface) -> Bool {
        guard !order.isEmpty else { return false }
        let m = surface.mapping()
        let bounds = surface.bounds
        var changed = false
        for (region, element) in regions.values {
            let area = region.area
            let w = area.width * m.scale
            let h = area.height * m.scale
            let rect = NSRect(x: m.dx + area.minX * m.scale, y: bounds.height - (m.dy + area.minY * m.scale) - h,
                              width: w, height: h)
            if rect != element.accessibilityFrameInParentSpace() {
                element.setAccessibilityFrameInParentSpace(rect)
                changed = true
            }
        }
        return changed
    }

    private static func sameText(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return first.utf8.elementsEqual(second.utf8)
    }
}

@MainActor
private final class SurfaceRegionElement: NSAccessibilityElement {
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        !NSStringFromSelector(selector).hasPrefix("accessibilityPerform")
            && super.isAccessibilitySelectorAllowed(selector)
    }

    override func accessibilityFrame() -> NSRect {
        let frame = accessibilityFrameInParentSpace()
        if !frame.isEmpty { return super.accessibilityFrame() }

        // AppKit falls back to the factory's absolute frame for an empty
        // parent-space rect. Keep zero-size areas anchored to the view too.
        guard let surface = accessibilityParent() as? DrawingSurface else { return .zero }
        return MainActor.assumeIsolated {
            let parent = surface.accessibilityFrame()
            return frame.offsetBy(dx: parent.minX, dy: parent.minY)
        }
    }
}
