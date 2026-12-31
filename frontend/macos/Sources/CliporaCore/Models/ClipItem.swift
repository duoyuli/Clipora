import Foundation

// MARK: - ClipKind

/// The five clipboard content categories, in parser priority order (file > image > richText > link > text).
public enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text
    case link
    case image
    case richText
    case file

    /// Chinese label shown in the UI ("文本", "链接", "图片", "富文本", "文件").
    public var displayName: String {
        switch self {
        case .text: return L("文本", "Text")
        case .link: return L("链接", "Link")
        case .image: return L("图片", "Image")
        case .richText: return L("富文本", "Rich Text")
        case .file: return L("文件", "File")
        }
    }

    /// Representative type colour.
    public var typeColorHex: String {
        switch self {
        case .text: return "#FF9F2E"     // 琥珀
        case .link: return "#2FB4FF"     // 蓝
        case .image: return "#C87AFB"    // 紫
        case .richText: return "#FF6259" // 珊瑚红
        case .file: return "#16BAAA"     // 青绿
        }
    }
}

// MARK: - Value types

public struct PixelSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var displayText: String { L("\(width) × \(height) 像素", "\(width) × \(height) pixels") }
}

/// Metadata about one file referenced by a `file` clip. Files are not copied into the data
/// directory; only their paths and metadata are stored.
public struct CapturedFile: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var sizeBytes: Int64
    public var exists: Bool
    public var typeDescription: String

    public init(
        path: String,
        name: String,
        isDirectory: Bool = false,
        sizeBytes: Int64 = 0,
        exists: Bool = true,
        typeDescription: String = L("文件", "File")
    ) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.exists = exists
        self.typeDescription = typeDescription
    }
}

public struct ClipItem: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: ClipKind
    public var title: String
    public var plainText: String
    public var previewText: String
    public var sourceName: String
    public var sourceBundleID: String?
    /// Time of the most recent copy of this content (updated on dedupe). Also the
    /// ordering key of the system "剪贴板历史" board (newest first).
    public var createdAt: Date
    public var contentHash: String
    public var byteSize: Int
    public var url: String?
    public var files: [CapturedFile]
    public var imageSize: PixelSize?
    /// Text recognized in an image, for searching only; empty when there is none or it wasn't read yet.
    public var imageText: String
    public var characterCount: Int
    /// Attachment file name relative to `AppPaths.attachmentsDirectory` (image/richText payload).
    public var attachmentFile: String?
    /// UTI string of the attachment payload, e.g. "public.png" or "public.rtf".
    public var attachmentType: String?
    /// True when text was truncated (preview or the 5 MB full-text cap) or metadata was clamped.
    public var truncated: Bool
    /// Derived from `pins`: true when pinned to at least one custom pinboard.
    public var isPinned: Bool
    /// Derived from `pins`: custom board ids this item is pinned to.
    public var pinnedBoardIDs: [String]

    public var fileNames: [String] { files.map(\.name) }

    public init(
        id: String = UUID().uuidString,
        kind: ClipKind,
        title: String,
        plainText: String,
        previewText: String,
        sourceName: String,
        sourceBundleID: String? = nil,
        createdAt: Date = Date(),
        contentHash: String,
        byteSize: Int = 0,
        url: String? = nil,
        files: [CapturedFile] = [],
        imageSize: PixelSize? = nil,
        imageText: String = "",
        characterCount: Int = 0,
        attachmentFile: String? = nil,
        attachmentType: String? = nil,
        truncated: Bool = false,
        isPinned: Bool = false,
        pinnedBoardIDs: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.plainText = plainText
        self.previewText = previewText
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
        self.createdAt = createdAt
        self.contentHash = contentHash
        self.byteSize = byteSize
        self.url = url
        self.files = files
        self.imageSize = imageSize
        self.imageText = imageText
        self.characterCount = characterCount
        self.attachmentFile = attachmentFile
        self.attachmentType = attachmentType
        self.truncated = truncated
        self.isPinned = isPinned
        self.pinnedBoardIDs = pinnedBoardIDs
    }
}
