import CoreGraphics
import Foundation

/// Compares two documents object by object, following every reference from the
/// catalog and the document information.
struct PDFObjectComparison {
    /// Entries that are meant to differ, by dictionary of the first document.
    let changes: [CGPDFDictionaryRef: [String: Data?]]
    /// Pairs still to compare. A list instead of recursion, because a chain of
    /// objects (bookmarks) can be of any length.
    private var pending: [(CGPDFObjectRef?, CGPDFObjectRef?)] = []
    /// What the first document has led to already; its references form cycles.
    /// Arrays, dictionaries and streams, which are different types in Swift.
    private var seen: Set<AnyHashable> = []

    /// A copy decodes and deflates a stream's data again, which these describe.
    private static let encoding: Set<String> = ["Length", "Filter", "DecodeParms", "DL"]

    init(changes: [CGPDFDictionaryRef: [String: Data?]]) {
        self.changes = changes
    }

    /// Whether everything but `changes` is the same.
    mutating func matches(_ before: CGPDFDocument, _ after: CGPDFDocument) -> Bool {
        guard let first = before.catalog, let second = after.catalog, matchEntries(first, second) else { return false }
        switch (before.info, after.info) {
        case (nil, nil): break
        case let (first?, second?): guard matchEntries(first, second) else { return false }
        default: return false
        }
        while let (first, second) = pending.popLast() {
            guard match(first, second) else { return false }
        }
        return true
    }

    /// An entry that leads nowhere is the null object.
    private static func type(of object: CGPDFObjectRef?) -> CGPDFObjectType {
        object.map { CGPDFObjectGetType($0) } ?? .null
    }

    private mutating func match(_ first: CGPDFObjectRef?, _ second: CGPDFObjectRef?) -> Bool {
        let type = Self.type(of: first), other = Self.type(of: second)
        guard type != .null, other != .null, let first, let second else { return type == other }
        // A whole real number is written without a decimal point.
        if [.integer, .real].contains(type), [.integer, .real].contains(other) {
            var a: CGPDFReal = 0, b: CGPDFReal = 0
            guard CGPDFObjectGetValue(first, .real, &a), CGPDFObjectGetValue(second, .real, &b) else { return false }
            return a == b
        }
        guard type == other else { return false }
        switch type {
        case .boolean:
            var a: CGPDFBoolean = 0, b: CGPDFBoolean = 0
            return CGPDFObjectGetValue(first, .boolean, &a) && CGPDFObjectGetValue(second, .boolean, &b) && a == b
        case .name:
            var a: UnsafePointer<CChar>?, b: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(first, .name, &a), CGPDFObjectGetValue(second, .name, &b), let a, let b else { return false }
            return strcmp(a, b) == 0
        case .string:
            var a: CGPDFStringRef?, b: CGPDFStringRef?
            guard CGPDFObjectGetValue(first, .string, &a), CGPDFObjectGetValue(second, .string, &b), let a, let b else { return false }
            return PDFObjectWriter.hexString(a) == PDFObjectWriter.hexString(b)
        case .array:
            var a: CGPDFArrayRef?, b: CGPDFArrayRef?
            guard CGPDFObjectGetValue(first, .array, &a), CGPDFObjectGetValue(second, .array, &b), let a, let b else { return false }
            guard seen.insert(a).inserted else { return true }
            let count = CGPDFArrayGetCount(a)
            guard count == CGPDFArrayGetCount(b) else { return false }
            for index in 0..<count { pending.append((Self.entry(index, of: a), Self.entry(index, of: b))) }
            return true
        case .dictionary:
            var a: CGPDFDictionaryRef?, b: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(first, .dictionary, &a), CGPDFObjectGetValue(second, .dictionary, &b), let a, let b else { return false }
            return matchEntries(a, b)
        case .stream:
            var a: CGPDFStreamRef?, b: CGPDFStreamRef?
            guard CGPDFObjectGetValue(first, .stream, &a), CGPDFObjectGetValue(second, .stream, &b), let a, let b else { return false }
            guard seen.insert(a).inserted else { return true }
            guard let entries = CGPDFStreamGetDictionary(a), let others = CGPDFStreamGetDictionary(b) else { return false }
            return Self.data(of: a) == Self.data(of: b) && matchEntries(entries, others, skipping: Self.encoding)
        default:
            return false
        }
    }

    private static func entry(_ index: Int, of array: CGPDFArrayRef) -> CGPDFObjectRef? {
        var object: CGPDFObjectRef?
        return CGPDFArrayGetObject(array, index, &object) ? object : nil
    }

    /// The decoded data; empty when there is none, which is how some empty
    /// streams read.
    private static func data(of stream: CGPDFStreamRef) -> Data {
        var format = CGPDFDataFormat.raw
        return CGPDFStreamCopyData(stream, &format).map { $0 as Data } ?? Data()
    }

    private mutating func matchEntries(_ first: CGPDFDictionaryRef, _ second: CGPDFDictionaryRef, skipping: Set<String> = []) -> Bool {
        guard seen.insert(first).inserted else { return true }
        let skipped = skipping.union(changes[first].map { Array($0.keys) } ?? [])
        let before = Self.entries(of: first, skipping: skipped), after = Self.entries(of: second, skipping: skipped)
        guard before.count == after.count else { return false }
        for (key, object) in before {
            guard let other = after[key] else { return false }
            pending.append((object, other))
        }
        return true
    }

    /// The entries of `dictionary` by the bytes of their keys, without null ones.
    private static func entries(of dictionary: CGPDFDictionaryRef, skipping: Set<String>) -> [[UInt8]: CGPDFObjectRef] {
        var out: [[UInt8]: CGPDFObjectRef] = [:]
        CGPDFDictionaryApplyBlock(dictionary, { key, object, _ in
            let bytes = PDFObjectWriter.bytes(key)
            if CGPDFObjectGetType(object) != .null, !skipping.contains(String(decoding: bytes, as: UTF8.self)) { out[bytes] = object }
            return true
        }, nil)
        return out
    }
}
