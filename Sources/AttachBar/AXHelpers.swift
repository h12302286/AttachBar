import AppKit
import ApplicationServices

/// Dünne, typsichere Hülle um die AXUIElement-C-API.
extension AXUIElement {
    func attribute<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    func element(_ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    var role: String? { attribute(kAXRoleAttribute) }
    var parent: AXUIElement? { element(kAXParentAttribute) }

    /// Bildschirmrahmen in AX-Koordinaten (Ursprung oben links am Hauptbildschirm).
    var axFrame: CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(self, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = posRef, let s = sizeRef else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        guard size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// Text des Elements: AXValue, sonst über AXStringForRange (manche contenteditable-Felder).
    var textContent: String? {
        if let s: String = attribute(kAXValueAttribute) { return s }
        guard let count: Int = attribute(kAXNumberOfCharactersAttribute), count > 0 else { return nil }
        var range = CFRange(location: 0, length: min(count, 20_000))
        guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(self, kAXStringForRangeParameterizedAttribute as CFString,
                                                        rangeValue, &out) == .success else { return nil }
        return out as? String
    }

    func set(_ name: String, _ value: CFTypeRef) {
        AXUIElementSetAttributeValue(self, name as CFString, value)
    }
}

extension CGRect {
    /// AX-Koordinaten (oben links) in Cocoa-Koordinaten (unten links) umrechnen.
    var flippedToCocoa: CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: minX, y: primaryHeight - maxY, width: width, height: height)
    }
}
