import Foundation

// MusicJSCore publishes its header from updateProperty(_:value:). Read the
// Swift types in Swift and keep replacement storage alive for that call only.
@_cdecl("CRTryHeader")
public func tryHeader(_ key: UnsafeRawPointer, _ value: UnsafeRawPointer,
                      _ owner: UnsafeMutableRawPointer) -> Bool {
    let field = key.assumingMemoryBound(to: String.self).pointee
    guard field == "title" || field == "subtitle",
          let original = value.assumingMemoryBound(to: Any?.self).pointee as? String,
          let corrected = CRHeaderName(original), corrected != original else { return false }
    var replacement: Any? = corrected
    withUnsafePointer(to: &replacement) { CRForwardHeader(key, $0, owner) }
    return true
}
