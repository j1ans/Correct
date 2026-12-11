import Foundation

// MusicJSCore publishes its header from updateProperty(_:value:). Track
// only the source spelling and last value, never retaining the page itself.
private final class HeaderState {
    var fields: [String: (source: String, displayed: String)] = [:]
}
private let headers = NSMapTable<AnyObject, HeaderState>.weakToStrongObjects()

@_cdecl("CRTryHeader")
public func tryHeader(_ key: UnsafeRawPointer, _ value: UnsafeRawPointer,
                      _ owner: UnsafeMutableRawPointer) -> Bool {
    let field = key.assumingMemoryBound(to: String.self).pointee
    guard field == "title" || field == "subtitle" else { return false }
    let original = value.assumingMemoryBound(to: Any?.self).pointee as? String
    let corrected = original.flatMap { CRHeaderName($0) }
    if Thread.isMainThread {
        let page = Unmanaged<AnyObject>.fromOpaque(owner).takeUnretainedValue()
        let state = headers.object(forKey: page) ?? HeaderState()
        if let raw = original, !raw.isEmpty {
            state.fields[field] = (raw, corrected ?? raw)
        } else {
            state.fields.removeValue(forKey: field)
        }
        headers.setObject(state, forKey: page)
    }
    guard let name = corrected, name != original else { return false }
    var replacement: Any? = name
    withUnsafePointer(to: &replacement) { CRForwardHeader(key, $0, owner) }
    return true
}

@_cdecl("CRRefreshHeaders")
public func refreshHeaders() {
    for page in headers.keyEnumerator().allObjects {
        let owner = page as AnyObject
        guard let state = headers.object(forKey: owner) else { continue }
        for (field, entry) in state.fields {
            let result = CRHeaderName(entry.source) ?? entry.source
            guard result != entry.displayed else { continue }
            state.fields[field] = (entry.source, result)
            var key = field
            var replacement: Any? = result
            withUnsafePointer(to: &key) { keyPointer in
                withUnsafePointer(to: &replacement) { valuePointer in
                    CRForwardHeader(keyPointer, valuePointer, Unmanaged.passUnretained(owner).toOpaque())
                }
            }
        }
    }
}
