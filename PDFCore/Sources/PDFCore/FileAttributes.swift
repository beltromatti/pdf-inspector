import Foundation

/// File metadata on disk: dates, tags, comments, origin and extended attributes.
public struct FileAttributes: Equatable, Sendable {
    public var creation: Date?
    public var modification: Date?
    public var added: Date?
    public var lastOpened: Date?
    public var tags: [String] = []
    public var comment = ""
    public var whereFroms: [String] = []
    public var quarantine: String?
    public var isLocked = false
    public var hidesExtension = false
    /// Other extended attributes, raw.
    public var extended: [String: Data] = [:]
    public private(set) var size = 0
    public private(set) var owner = ""
    public private(set) var permissions = 0

    static let commentKey = "com.apple.metadata:kMDItemFinderComment", fromKey = "com.apple.metadata:kMDItemWhereFroms"
    static let quarantineKey = "com.apple.quarantine", openedKey = "com.apple.lastuseddate#PS",
        tagsKey = "com.apple.metadata:_kMDItemUserTags"
    static let handled: Set = [
        commentKey, fromKey, quarantineKey, openedKey, tagsKey, "com.apple.FinderInfo", "com.apple.provenance", "com.apple.macl",
    ]

    public init() {}

    public init(url: URL) {
        var u = url
        u.removeAllCachedResourceValues()
        let v = try? u.resourceValues(forKeys: [
            .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey, .tagNamesKey, .isUserImmutableKey,
            .hasHiddenExtensionKey, .fileSizeKey,
        ])
        creation = v?.creationDate
        modification = v?.contentModificationDate
        added = v?.addedToDirectoryDate
        tags = v?.tagNames ?? []
        isLocked = v?.isUserImmutable ?? false
        hidesExtension = v?.hasHiddenExtension ?? false
        size = v?.fileSize ?? 0
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        owner = a?[.ownerAccountName] as? String ?? ""
        permissions = (a?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        for n in Self.names(url) {
            guard let d = Self.read(url, n) else { continue }
            switch n {
            case Self.commentKey: comment = Self.plist(d) as? String ?? ""
            case Self.fromKey: whereFroms = Self.plist(d) as? [String] ?? []
            case Self.quarantineKey: quarantine = String(data: d, encoding: .utf8)
            case Self.openedKey where d.count >= 8:
                lastOpened = Date(timeIntervalSince1970: Double(d.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }))
            case _ where Self.handled.contains(n): break
            default: extended[n] = d
            }
        }
    }

    /// Applies only what changed. Dates have to be written last.
    public func apply(from o: FileAttributes, to url: URL) throws {
        let ns = url as NSURL
        if o.isLocked { try ns.setResourceValue(false, forKey: .isUserImmutableKey) }
        if tags != o.tags { try ns.setResourceValue(tags, forKey: .tagNamesKey) }
        if hidesExtension != o.hidesExtension { try ns.setResourceValue(hidesExtension, forKey: .hasHiddenExtensionKey) }
        if comment != o.comment { try Self.write(url, Self.commentKey, comment.isEmpty ? nil : Self.binary(comment)) }
        if whereFroms != o.whereFroms { try Self.write(url, Self.fromKey, whereFroms.isEmpty ? nil : Self.binary(whereFroms)) }
        if quarantine != o.quarantine { try Self.write(url, Self.quarantineKey, quarantine.map { Data($0.utf8) }) }
        if lastOpened != o.lastOpened {
            try Self.write(
                url, Self.openedKey,
                lastOpened.map { d in
                    withUnsafeBytes(of: Int64(d.timeIntervalSince1970)) { Data($0) } + Data(count: 8)
                })
        }
        for k in o.extended.keys where extended[k] == nil { try Self.write(url, k, nil) }
        if modification != o.modification, let modification {
            try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: url.path)
        }
        // Setting an earlier modification date would drag the creation date back with it
        if let creation, creation != o.creation || modification != o.modification {
            try FileManager.default.setAttributes([.creationDate: creation], ofItemAtPath: url.path)
        }
        if isLocked { try ns.setResourceValue(true, forKey: .isUserImmutableKey) }
    }

    /// Atomic replacement that keeps the original permissions, tags, attributes and creation date.
    public static func replace(_ url: URL, with data: Data) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            try data.write(to: url, options: .atomic)
            return
        }
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: dir) }
        let tmp = dir.appending(path: url.lastPathComponent)
        try data.write(to: tmp)
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
    }

    // MARK: xattr

    private static func names(_ url: URL) -> [String] {
        let n = listxattr(url.path, nil, 0, 0)
        guard n > 0 else { return [] }
        var b = [CChar](repeating: 0, count: n)
        let r = listxattr(url.path, &b, n, 0)
        return r > 0 ? b[0..<r].split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) } : []
    }
    private static func read(_ url: URL, _ name: String) -> Data? {
        let n = getxattr(url.path, name, nil, 0, 0, 0)
        guard n >= 0 else { return nil }
        var b = [UInt8](repeating: 0, count: n)
        return getxattr(url.path, name, &b, n, 0, 0) >= 0 ? Data(b) : nil
    }
    private static func write(_ url: URL, _ name: String, _ d: Data?) throws {
        let r =
            d.map { v in v.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, v.count, 0, 0) } }
            ?? removexattr(url.path, name, 0)
        if r != 0, errno != ENOATTR {
            throw PDFError.io(L("The attribute “\(name)” could not be changed: \(String(cString: strerror(errno)))"))
        }
    }
    private static func plist(_ d: Data) -> Any? { try? PropertyListSerialization.propertyList(from: d, format: nil) }
    private static func binary(_ v: Any) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: v, format: .binary, options: 0)
    }
}
