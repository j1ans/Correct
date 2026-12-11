import Foundation

// Stand in for the two C bridge functions. Drive the real Swift code with
// the same optional value and property name that MusicJSCore sends.
private var names: [String: String] = [:]
private final class Page: NSObject {
    var writes: [String] = []
    func update(_ key: String, _ value: Any?) -> Bool {
        withUnsafePointer(to: key) { field in
            withUnsafePointer(to: value) { newValue in
                tryHeader(field, newValue, Unmanaged.passUnretained(self).toOpaque())
            }
        }
    }
}
func CRHeaderName(_ raw: String) -> String? { names[raw] }
func CRForwardHeader(_ key: UnsafeRawPointer, _ value: UnsafeRawPointer, _ owner: UnsafeMutableRawPointer) {
    let page = Unmanaged<Page>.fromOpaque(owner).takeUnretainedValue()
    let property = key.assumingMemoryBound(to: String.self).pointee
    let text = value.assumingMemoryBound(to: Any?.self).pointee as! String
    page.writes.append(property + "=" + text)
}

@main
struct HeaderTests {
    static func main() {
        let page = Page()
        precondition(!page.update("title", "ラナ"))
        precondition(!page.update("description", "ラナ"))
        names = ["ラナ": "Lana"]
        refreshHeaders()
        refreshHeaders()
        precondition(page.writes == ["title=Lana"])
        names = [:]
        refreshHeaders()
        precondition(page.writes.last == "title=ラナ")
        precondition(!page.update("title", "New artist"))
        names = ["ラナ": "Lana"]
        refreshHeaders()
        precondition(page.writes.count == 2)
        precondition(page.update("subtitle", "ラナ"))
        precondition(page.writes.last == "subtitle=Lana")
        precondition(!page.update("subtitle", nil))
        names = [:]
        refreshHeaders()
        precondition(page.writes.count == 3)
        weak var released: Page?
        autoreleasepool {
            let temporary = Page()
            released = temporary
            precondition(!temporary.update("title", "ラナ"))
        }
        precondition(released == nil)
        refreshHeaders()
        print("Header refresh, cache hits, reuse, removal and page lifetime passed.")
    }
}
