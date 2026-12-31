//
//  ClipDisplay.swift
//  CliporaCore
//
//  Display helpers shared by UI and tests: relative time labels, footer text,
//  human-readable sizes and multi-keyword search matching.
//

import Foundation

public extension ClipItem {
    /// Recompute generated labels when the language changes. Never translate user text.
    var displayTitle: String {
        if kind == .image, let size = imageSize {
            return L("图片", "Image") + " \(size.width) × \(size.height)"
        }
        if kind == .file, files.count > 1 {
            return L("\(files[0].name) 等 \(files.count) 项", "\(files[0].name) and others (\(files.count) items)")
        }
        return title
    }
}

public extension CapturedFile {
    var displayType: String {
        if isDirectory { return L("文件夹", "Folder") }
        let ext = (name as NSString).pathExtension.uppercased()
        return ext.isEmpty ? L("文件", "File") : ext
    }
}

public enum ClipDisplay {
    /// "刚刚" / "N 分钟前" / "N 小时前" / "昨天" / "M月d日" / "yyyy年M月d日".
    public static func relativeTimeText(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return L("刚刚", "Just now") }
        if seconds < 3600 { return L("\(Int(seconds / 60)) 分钟前", "\(Int(seconds / 60)) min ago") }
        if calendar.isDate(date, inSameDayAs: now) {
            return L("\(Int(seconds / 3600)) 小时前", "\(Int(seconds / 3600)) hr ago")
        }
        let startOfDate = calendar.startOfDay(for: date)
        let startOfNow = calendar.startOfDay(for: now)
        if let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: startOfNow),
           calendar.isDate(startOfDate, inSameDayAs: yesterdayStart) {
            return L("昨天", "Yesterday")
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let nowComps = calendar.dateComponents([.year], from: now)
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        if let year = comps.year, let currentYear = nowComps.year, year != currentYear {
            return L("\(year)年\(month)月\(day)日", "\(year)-\(month)-\(day)")
        }
        return L("\(month)月\(day)日", "\(month)/\(day)")
    }

    /// Human-readable byte size, e.g. "512 字节", "186 KB", "2.4 MB".
    public static func fileSizeText(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value < 1024 { return L("\(value) 字节", "\(value) B") }
        let kb = Double(value) / 1024.0
        if kb < 1024 { return kb < 10 ? String(format: "%.1f KB", kb) : String(format: "%.0f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1024.0
        return String(format: "%.2f GB", gb)
    }

    /// Grouped character count, e.g. "1,234".
    public static func characterCountText(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    /// Card footer text.
    public static func footerText(for item: ClipItem) -> String {
        switch item.kind {
        case .text:
            return L("\(characterCountText(item.characterCount)) 个字符", "\(characterCountText(item.characterCount)) chars")
        case .link:
            return item.sourceName.isEmpty ? L("链接", "Link") : L("来自 \(item.sourceName)", "From \(item.sourceName)")
        case .image:
            if let size = item.imageSize { return size.displayText }
            return item.sourceName.isEmpty ? L("图片", "Image") : L("来自 \(item.sourceName)", "From \(item.sourceName)")
        case .richText:
            return L("富文本 · \(characterCountText(item.characterCount)) 个字符", "Rich Text · \(characterCountText(item.characterCount)) chars")
        case .file:
            if item.files.isEmpty { return L("文件", "File") }
            let total = item.files.reduce(Int64(0)) { $0 + $1.sizeBytes }
            if item.files.count == 1 {
                let file = item.files[0]
                return "\(file.displayType) · \(fileSizeText(file.sizeBytes))"
            }
            return L("\(item.files.count) 项 · \(fileSizeText(total))", "\(item.files.count) items · \(fileSizeText(total))")
        }
    }
}

public enum ClipSearch {
    public static func tokens(of query: String) -> [String] {
        query.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }

    /// Search haystack: title, preview/body, URL, source app, file names, Chinese type name, plain text, text in images and pinned board names.
    public static func haystack(for item: ClipItem, pinnedBoardNames: [String] = []) -> String {
        var parts: [String] = [
            item.displayTitle,
            item.previewText,
            item.plainText,
            item.url ?? "",
            item.sourceName,
            item.kind.displayName,
            item.fileNames.joined(separator: " ")
        ]
        if !item.imageText.isEmpty {
            // Recognized text has spaces and line breaks where nobody would type them, e.g. "2 分钟前".
            parts += [item.imageText, item.imageText.filter { !$0.isWhitespace }]
        }
        parts.append(contentsOf: pinnedBoardNames)
        return parts.joined(separator: " ").lowercased()
    }

    /// Multi-keyword AND match (whitespace separated, case-insensitive).
    public static func matches(_ item: ClipItem, query: String, pinnedBoardNames: [String] = []) -> Bool {
        let terms = tokens(of: query)
        guard !terms.isEmpty else { return true }
        let text = haystack(for: item, pinnedBoardNames: pinnedBoardNames)
        return terms.allSatisfy { text.contains($0) }
    }

    public static func filter(_ items: [ClipItem], query: String, pinnedBoardNames: [String: [String]] = [:]) -> [ClipItem] {
        let terms = tokens(of: query)
        guard !terms.isEmpty else { return items }
        return items.filter { matches($0, query: query, pinnedBoardNames: pinnedBoardNames[$0.id] ?? []) }
    }
}
