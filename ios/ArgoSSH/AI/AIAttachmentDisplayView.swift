import SwiftUI
import UIKit
import AVKit
import AVFoundation
import PDFKit
import ImageIO

// MARK: - 附件直接显示（消息内 / 待发区）
//
// Wentao 要求：不要点开看，要直接能看。图片直接显示图片本身，
// 视频内嵌播放，文件直接显示页图/正文/转写；点开大图只是附加。
// 原文件只存本地 AIWorkspace 供直接显示，不新增发送给模型的内容。

enum AIAttachmentDisplayCategory: Equatable {
    case image, video, pdf, audio, text, unrecognized
}

struct AIAttachmentVisibleText: Equatable {
    var text: String
    var truncated: Bool
}

enum AIAttachmentDisplayLogic {
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "caf", "flac", "aiff", "amr",
    ]

    static func category(for attachment: AIAttachment) -> AIAttachmentDisplayCategory {
        if attachment.kind == .image { return .image }
        if attachment.kind == .video { return .video }
        let ext = (attachment.name as NSString).pathExtension.lowercased()
        let mime = attachment.mimeType.lowercased()
        if ext == "pdf" || mime == "application/pdf" { return .pdf }
        if mime.hasPrefix("audio/") || audioExtensions.contains(ext) {
            return .audio
        }
        if let text = attachment.textContent,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text
        }
        if let transcript = attachment.transcript,
           !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .audio
        }
        return .unrecognized
    }

    static func formattedByteCount(_ byteCount: Int?) -> String? {
        guard let byteCount, byteCount > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(byteCount),
                                         countStyle: .file)
    }

    static func formattedDuration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// 相对路径只允许 AIWorkspace 内的普通路径段，拒绝绝对路径与穿越。
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !path.contains("\0") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    static func resolvedURL(relativePath: String, workspaceURL: URL) -> URL? {
        guard isSafeRelativePath(relativePath) else { return nil }
        let workspace = workspaceURL.resolvingSymlinksInPath()
            .standardizedFileURL
        let resolved = workspace.appendingPathComponent(relativePath)
            .resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(workspace.path + "/") else { return nil }
        return resolved
    }

    /// 同名文件互不覆盖：唯一前缀 + 原文件名（去掉路径分隔符）。
    static func uniqueStoredFileName(originalName: String, id: UUID) -> String {
        var base = (originalName as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty || base == "." || base == ".." { base = "attachment" }
        if base.count > 100 { base = String(base.suffix(100)) }
        return "\(id.uuidString)-\(base)"
    }

    static func visibleText(_ text: String, limit: Int) -> AIAttachmentVisibleText {
        guard limit > 0, text.count > limit else {
            return AIAttachmentVisibleText(text: text, truncated: false)
        }
        return AIAttachmentVisibleText(text: String(text.prefix(limit)),
                                       truncated: true)
    }
}

// MARK: - 原文件本地存储（AIWorkspace，缓存清理可清）

enum AIAttachmentFileStore {
    struct StoredFile: Equatable, Sendable {
        var relativePath: String
        var byteCount: Int?
    }

    static var workspaceURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("AIWorkspace", isDirectory: true)
    }

    /// 复制原文件到 AIWorkspace/Attachments/<唯一名>，返回相对路径。
    /// 只为本地直接显示；失败返回 nil，附件仍按原有内容发送。
    static func storeCopy(from url: URL, originalName: String) -> StoredFile? {
        let fm = FileManager.default
        let dir = workspaceURL.appendingPathComponent("Attachments",
                                                      isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileName = AIAttachmentDisplayLogic.uniqueStoredFileName(
                originalName: originalName, id: UUID())
            let dest = dir.appendingPathComponent(fileName)
            try fm.copyItem(at: url, to: dest)
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]))?
                .fileSize
            return StoredFile(relativePath: "Attachments/\(fileName)",
                              byteCount: size)
        } catch {
            return nil
        }
    }

    /// 当前可用的原文件 URL：先新相对路径，再旧 previewPath 兼容。
    static func resolvedURL(for attachment: AIAttachment) -> URL? {
        if let relative = attachment.storedRelativePath,
           let url = AIAttachmentDisplayLogic.resolvedURL(
               relativePath: relative, workspaceURL: workspaceURL),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let previewPath = attachment.previewPath,
           FileManager.default.fileExists(atPath: previewPath) {
            return URL(fileURLWithPath: previewPath)
        }
        return nil
    }

    /// 记录过原文件但现在不在了（缓存清理/临时文件被清/备份换机）。
    static func originalMissing(for attachment: AIAttachment) -> Bool {
        originalMissing(for: attachment,
                        hasResolvedURL: resolvedURL(for: attachment) != nil)
    }

    static func originalMissing(for attachment: AIAttachment,
                                hasResolvedURL: Bool) -> Bool {
        guard !hasResolvedURL else { return false }
        if attachment.storedRelativePath != nil { return true }
        if attachment.previewPath != nil,
           attachment.kind == .video
            || AIAttachmentDisplayLogic.category(for: attachment) == .audio {
            return true
        }
        return false
    }
}

// MARK: - 图片解码缓存（降采样，后台解码，滚动不重复大解码）

enum AIAttachmentImageCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func load(base64: String, key: String,
                     maxPixelSize: Int) async -> UIImage? {
        let cacheKey = "\(key)-\(maxPixelSize)-\(base64.count)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        let image = await Task.detached(priority: .userInitiated) {
            decodeThumbnail(base64: base64, maxPixelSize: maxPixelSize)
        }.value
        if let image {
            let cost = Int(image.size.width * image.size.height) * 4
            cache.setObject(image, forKey: cacheKey, cost: max(cost, 1))
        }
        return image
    }

    private static func decodeThumbnail(base64: String,
                                        maxPixelSize: Int) -> UIImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        return UIImage(data: data)
    }
}

/// base64 图片直接显示：保宽高比，高度封顶；解码走缓存+后台。
struct AIAttachmentBase64ImageView: View {
    let base64: String
    let cacheKey: String
    var maxWidth: CGFloat = 272
    var maxHeight: CGFloat = 360
    /// 网格/帧条用固定框填充裁切；单图用保比完整显示。
    var fillSize: CGSize? = nil

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                if let fillSize {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: fillSize.width, height: fillSize.height)
                        .clipped()
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: displaySize(for: image).width,
                               height: displaySize(for: image).height)
                }
            } else {
                placeholder
            }
        }
        .task(id: cacheKey) {
            let maxPixel = Int(max(maxWidth, maxHeight) * 3)
            let loaded = await AIAttachmentImageCache.load(
                base64: base64, key: cacheKey, maxPixelSize: max(maxPixel, 360))
            if Task.isCancelled { return }
            image = loaded
            failed = loaded == nil
        }
    }

    private func displaySize(for image: UIImage) -> CGSize {
        let width = max(image.size.width, 1)
        let height = max(image.size.height, 1)
        let scale = min(maxWidth / width, maxHeight / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private var placeholder: some View {
        let size = fillSize ?? CGSize(width: maxWidth,
                                      height: min(maxHeight, maxWidth * 0.75))
        return ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.accent.opacity(0.10))
            if failed {
                Image(systemName: "photo")
                    .foregroundStyle(GlassTheme.readableSecondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - PDF 页图（异步渲染 + 缓存）

enum AIAttachmentPDFPageCache {
    private static let cache = NSCache<NSString, NSArray>()

    static func load(url: URL, maxPages: Int = 4) async -> [UIImage] {
        let key = "\(url.path)-\(maxPages)" as NSString
        if let cached = cache.object(forKey: key) as? [UIImage] {
            return cached
        }
        let images = await Task.detached(priority: .userInitiated) {
            renderPages(url: url, maxPages: maxPages)
        }.value
        if !images.isEmpty {
            let cost = images.reduce(0) {
                $0 + Int($1.size.width * $1.size.height) * 4
            }
            cache.setObject(images as NSArray, forKey: key, cost: max(cost, 1))
        }
        return images
    }

    private static func renderPages(url: URL, maxPages: Int) -> [UIImage] {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return [] }
        var images: [UIImage] = []
        for index in 0..<min(doc.pageCount, maxPages) {
            guard let page = doc.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let scale = 900 / max(bounds.width, bounds.height)
            let size = CGSize(width: bounds.width * scale,
                              height: bounds.height * scale)
            images.append(page.thumbnail(of: size, for: .mediaBox))
        }
        return images
    }
}

/// PDF 直接显示页图：扫描件用已保存帧图，新附件从原文件渲染前几页。
struct AIAttachmentPDFPagesView: View {
    let attachment: AIAttachment
    let url: URL?
    var language: AppLanguage
    var maxWidth: CGFloat = 252
    var maxHeight: CGFloat = 340

    @State private var renderedPages: [UIImage] = []
    @State private var renderFinished = false

    var body: some View {
        Group {
            if !attachment.frameBase64s.isEmpty {
                framePages
            } else if url != nil && !renderedPages.isEmpty {
                renderedPageStrip
            } else if url != nil && !renderFinished {
                placeholder
            } else {
                EmptyView()
            }
        }
        .task(id: url?.path ?? "no-pdf-url") {
            guard attachment.frameBase64s.isEmpty, let url else { return }
            let pages = await AIAttachmentPDFPageCache.load(url: url)
            if Task.isCancelled { return }
            renderedPages = pages
            renderFinished = true
        }
    }

    private var framePages: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(attachment.frameBase64s.enumerated()),
                        id: \.offset) { index, frame in
                    VStack(spacing: 4) {
                        AIAttachmentBase64ImageView(
                            base64: frame,
                            cacheKey: "\(attachment.id.uuidString)-pdf-\(index)",
                            maxWidth: pageWidth, maxHeight: maxHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 12,
                                                        style: .continuous))
                        pageLabel(index)
                    }
                }
            }
        }
    }

    private var renderedPageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(renderedPages.enumerated()),
                        id: \.offset) { index, page in
                    VStack(spacing: 4) {
                        Image(uiImage: page)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: pageWidth, maxHeight: maxHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 12,
                                                        style: .continuous))
                        pageLabel(index)
                    }
                }
            }
        }
    }

    private var pageWidth: CGFloat {
        let count = max(attachment.frameBase64s.count, renderedPages.count)
        return count > 1 ? maxWidth * 0.82 : maxWidth
    }

    private func pageLabel(_ index: Int) -> some View {
        Text(L10n.tf("chat.attach.page", language, index + 1))
            .font(.caption2)
            .foregroundStyle(GlassTheme.readableSecondary)
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(GlassTheme.accent.opacity(0.08))
            ProgressView().controlSize(.small)
        }
        .frame(width: maxWidth, height: min(maxHeight, maxWidth * 1.2))
    }
}

// MARK: - 音频内嵌播放

final class AIAttachmentAudioController: ObservableObject {
    @Published var isPlaying = false
    @Published var currentSeconds: Double = 0
    @Published var durationSeconds: Double = 0

    private var player: AVPlayer?
    private var observer: Any?
    private var loadedPath: String?

    func setup(url: URL, fallbackDuration: Double?) {
        guard loadedPath != url.path else { return }
        stopAndRelease()
        loadedPath = url.path
        if let fallbackDuration, fallbackDuration > 0 {
            durationSeconds = fallbackDuration
        }
        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer
        observer = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = CMTimeGetSeconds(time)
            if seconds.isFinite { self.currentSeconds = seconds }
            if let duration = self.player?.currentItem?.duration {
                let total = CMTimeGetSeconds(duration)
                if total.isFinite, total > 0 {
                    self.durationSeconds = total
                    if seconds >= total - 0.05 { self.isPlaying = false }
                }
            }
        }
        let controller = self
        Task {
            if let duration = try? await item.asset.load(.duration) {
                let total = CMTimeGetSeconds(duration)
                if total.isFinite, total > 0 {
                    await MainActor.run {
                        controller.durationSeconds = total
                    }
                }
            }
        }
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        if durationSeconds > 0, currentSeconds >= durationSeconds - 0.1 {
            player.seek(to: .zero)
            currentSeconds = 0
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func stopAndRelease() {
        if let observer, let player {
            player.removeTimeObserver(observer)
        }
        observer = nil
        player?.pause()
        player = nil
        loadedPath = nil
        isPlaying = false
        currentSeconds = 0
    }
}

struct AIAttachmentAudioPlayerView: View {
    let url: URL
    var fallbackDuration: Double?
    var language: AppLanguage

    @StateObject private var controller = AIAttachmentAudioController()

    var body: some View {
        HStack(spacing: 10) {
            Button {
                controller.toggle()
            } label: {
                Image(systemName: controller.isPlaying
                      ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(GlassTheme.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t(controller.isPlaying
                                       ? "chat.attach.pause"
                                       : "chat.attach.play", language))
            VStack(alignment: .leading, spacing: 4) {
                progressBar
                HStack {
                    Text(AIAttachmentDisplayLogic.formattedDuration(
                        max(controller.currentSeconds, 0.1)) ?? "0:00")
                    Spacer()
                    Text(AIAttachmentDisplayLogic.formattedDuration(
                        controller.durationSeconds) ?? "--:--")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(GlassTheme.readableSecondary)
            }
        }
        .onAppear {
            controller.setup(url: url, fallbackDuration: fallbackDuration)
        }
        .onChange(of: url.path) { _, _ in
            controller.setup(url: url, fallbackDuration: fallbackDuration)
        }
        .onDisappear { controller.stopAndRelease() }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(GlassTheme.accent.opacity(0.16))
                Capsule().fill(GlassTheme.accent)
                    .frame(width: geo.size.width * progress)
            }
        }
        .frame(height: 5)
    }

    private var progress: CGFloat {
        guard controller.durationSeconds > 0 else { return 0 }
        return min(max(controller.currentSeconds
                       / controller.durationSeconds, 0), 1)
    }
}

// MARK: - 视频内嵌播放 / 帧图降级

struct AIAttachmentVideoView: View {
    let attachment: AIAttachment
    let url: URL?
    var language: AppLanguage
    var maxWidth: CGFloat = 272
    var maxHeight: CGFloat = 360
    var compact = false

    @State private var player: AVPlayer?
    @State private var playerPath: String?
    @State private var aspectRatio: CGFloat = 16.0 / 9.0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url {
                playerView(url: url)
            } else {
                frameFallback
            }
            if let transcript = attachment.transcript,
               !transcript.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty {
                AIAttachmentTextBlock(
                    title: L10n.t("chat.attach.transcript", language),
                    text: transcript,
                    limit: compact ? 300 : 2_000,
                    language: language,
                    lineLimit: compact ? 3 : nil)
            } else if !compact, let note = attachment.note,
                      !note.trimmingCharacters(
                          in: .whitespacesAndNewlines).isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .textSelection(.enabled)
            }
        }
        .onDisappear { player?.pause() }
        .onChange(of: url?.path) { _, newPath in
            if newPath == nil { player?.pause() }
        }
    }

    private func playerView(url: URL) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let player {
                    VideoPlayer(player: player)
                } else {
                    posterOrPlaceholder
                }
            }
            .frame(width: maxWidth, height: playerHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let duration = AIAttachmentDisplayLogic.formattedDuration(
                attachment.durationSeconds) {
                Text(duration)
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(8)
            }
        }
        .task(id: url.path) {
            if playerPath != url.path {
                player?.pause()
                player = AVPlayer(url: url)
                playerPath = url.path
            }
            await loadAspectRatio(url: url)
        }
    }

    private var playerHeight: CGFloat {
        min(maxHeight, maxWidth / max(aspectRatio, 0.2))
    }

    private func loadAspectRatio(url: URL) async {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video),
              let track = tracks.first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform)
        else { return }
        let transformed = size.applying(transform)
        let width = abs(transformed.width)
        let height = abs(transformed.height)
        guard width > 0, height > 0 else { return }
        await MainActor.run {
            aspectRatio = min(max(width / height, 0.45), 2.2)
        }
    }

    @ViewBuilder
    private var posterOrPlaceholder: some View {
        if let first = attachment.frameBase64s.first {
            AIAttachmentBase64ImageView(
                base64: first,
                cacheKey: "\(attachment.id.uuidString)-video-poster",
                maxWidth: maxWidth, maxHeight: maxHeight,
                fillSize: CGSize(width: maxWidth, height: playerHeight))
        } else {
            ZStack {
                Color.black.opacity(0.85)
                ProgressView().tint(.white)
            }
        }
    }

    @ViewBuilder
    private var frameFallback: some View {
        if let first = attachment.frameBase64s.first {
            VStack(alignment: .leading, spacing: 6) {
                AIAttachmentBase64ImageView(
                    base64: first,
                    cacheKey: "\(attachment.id.uuidString)-video-frame-0",
                    maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16,
                                                style: .continuous))
                if attachment.frameBase64s.count > 1 {
                    frameStrip
                }
                Text(L10n.t("chat.attach.originalCleared", language))
                    .font(.caption)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
        } else {
            Text(L10n.t("chat.attach.originalCleared", language))
                .font(.caption)
                .foregroundStyle(GlassTheme.readableSecondary)
        }
    }

    private var frameStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(attachment.frameBase64s.enumerated()),
                        id: \.offset) { index, frame in
                    AIAttachmentBase64ImageView(
                        base64: frame,
                        cacheKey: "\(attachment.id.uuidString)-video-frame-\(index)",
                        maxWidth: 92, maxHeight: 64,
                        fillSize: CGSize(width: 92, height: 64))
                        .clipShape(RoundedRectangle(cornerRadius: 8,
                                                    style: .continuous))
                }
            }
        }
        .frame(width: maxWidth, alignment: .leading)
    }
}

// MARK: - 文件正文 / 卡片

/// 直接显示的正文块：限量渲染，截断明说，可选中复制。
struct AIAttachmentTextBlock: View {
    var title: String? = nil
    let text: String
    var limit: Int = 2_000
    var language: AppLanguage
    var lineLimit: Int? = nil
    private let visible: AIAttachmentVisibleText

    init(title: String? = nil, text: String, limit: Int = 2_000,
         language: AppLanguage, lineLimit: Int? = nil) {
        self.title = title
        self.text = text
        self.limit = limit
        self.language = language
        self.lineLimit = lineLimit
        self.visible = AIAttachmentDisplayLogic.visibleText(text, limit: limit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            Text(visible.text)
                .font(.footnote)
                .foregroundStyle(GlassTheme.readablePrimary)
                .lineLimit(lineLimit)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if visible.truncated {
                Text(L10n.tf("chat.attach.displayTruncated", language, limit))
                    .font(.caption2)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
        }
    }
}

struct AIAttachmentHeaderView: View {
    let attachment: AIAttachment
    var language: AppLanguage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .font(.title3)
                .foregroundStyle(GlassTheme.accent)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.name)
                    .font(.footnote.bold())
                    .foregroundStyle(GlassTheme.readablePrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let detail = detailText {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var iconName: String {
        switch AIAttachmentDisplayLogic.category(for: attachment) {
        case .image: return "photo"
        case .video: return "film"
        case .pdf: return "doc.richtext"
        case .audio: return "waveform"
        case .text: return "doc.text"
        case .unrecognized: return "doc"
        }
    }

    private var detailText: String? {
        var parts: [String] = []
        let ext = (attachment.name as NSString).pathExtension.uppercased()
        if !ext.isEmpty { parts.append(ext) }
        if let size = AIAttachmentDisplayLogic.formattedByteCount(
            attachment.byteCount) {
            parts.append(size)
        }
        if let duration = AIAttachmentDisplayLogic.formattedDuration(
            attachment.durationSeconds) {
            parts.append(duration)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 单个附件直接显示（消息内与待发区共用，compact 只缩小尺寸）。
struct AIAttachmentDirectView: View {
    let attachment: AIAttachment
    var language: AppLanguage
    var compact = false
    var onPreview: (() -> Void)? = nil

    var body: some View {
        switch AIAttachmentDisplayLogic.category(for: attachment) {
        case .image:
            imageView
        case .video:
            card {
                VStack(alignment: .leading, spacing: 8) {
                    AIAttachmentHeaderView(attachment: attachment,
                                           language: language)
                    AIAttachmentVideoView(
                        attachment: attachment,
                        url: AIAttachmentFileStore.resolvedURL(for: attachment),
                        language: language,
                        maxWidth: contentWidth,
                        maxHeight: compact ? 150 : 360,
                        compact: compact)
                }
            }
        case .pdf, .audio, .text, .unrecognized:
            card { fileContent }
        }
    }

    /// 消息可用宽度内的大卡：小屏自动收窄，不溢出头像与页边距。
    static var messageWidth: CGFloat {
        min(272, max(220, UIScreen.main.bounds.width - 114))
    }

    private var cardWidth: CGFloat {
        compact ? 248 : Self.messageWidth
    }
    private var contentWidth: CGFloat { cardWidth - 20 }

    private func card<Content: View>(
        @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(width: cardWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(GlassTheme.accent.opacity(0.10)))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(GlassTheme.accent.opacity(0.20), lineWidth: 1))
    }

    @ViewBuilder
    private var imageView: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                onPreview?()
            } label: {
                if let base64 = attachment.base64 {
                    AIAttachmentBase64ImageView(
                        base64: base64,
                        cacheKey: "\(attachment.id.uuidString)-image",
                        maxWidth: compact ? 156 : Self.messageWidth,
                        maxHeight: compact ? 118 : 360,
                        fillSize: compact
                            ? CGSize(width: 156, height: 118) : nil)
                        .clipShape(RoundedRectangle(cornerRadius: 16,
                                                    style: .continuous))
                } else {
                    Text(L10n.t("chat.attach.previewUnavailable", language))
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .frame(width: compact ? 156 : Self.messageWidth,
                               height: compact ? 118 : 180)
                        .background(
                            RoundedRectangle(cornerRadius: 16,
                                             style: .continuous)
                                .fill(GlassTheme.accent.opacity(0.10)))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(attachment.name)
            Text(captionText)
                .font(.caption2)
                .foregroundStyle(GlassTheme.readableSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: compact ? 156 : Self.messageWidth,
                       alignment: .trailing)
        }
    }

    private var captionText: String {
        if let size = AIAttachmentDisplayLogic.formattedByteCount(
            attachment.byteCount) {
            return "\(attachment.name) · \(size)"
        }
        return attachment.name
    }

    @ViewBuilder
    private var fileContent: some View {
        let category = AIAttachmentDisplayLogic.category(for: attachment)
        let url = AIAttachmentFileStore.resolvedURL(for: attachment)
        VStack(alignment: .leading, spacing: 8) {
            AIAttachmentHeaderView(attachment: attachment, language: language)
            if category == .pdf {
                AIAttachmentPDFPagesView(
                    attachment: attachment, url: url, language: language,
                    maxWidth: contentWidth,
                    maxHeight: compact ? 170 : 340)
            }
            if category == .audio {
                if let url {
                    AIAttachmentAudioPlayerView(
                        url: url,
                        fallbackDuration: attachment.durationSeconds,
                        language: language)
                } else if AIAttachmentFileStore.originalMissing(
                    for: attachment, hasResolvedURL: url != nil) {
                    clearedNote
                }
                if let transcript = attachment.transcript,
                   !transcript.trimmingCharacters(
                       in: .whitespacesAndNewlines).isEmpty {
                    AIAttachmentTextBlock(
                        title: L10n.t("chat.attach.transcript", language),
                        text: transcript,
                        limit: compact ? 360 : 2_000,
                        language: language,
                        lineLimit: compact ? 4 : nil)
                }
            }
            if let text = attachment.textContent,
               !text.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty,
               !(compact && category == .pdf
                 && (url != nil || !attachment.frameBase64s.isEmpty)) {
                AIAttachmentTextBlock(
                    title: category == .pdf
                        ? L10n.t("chat.attach.extractedText", language) : nil,
                    text: text,
                    limit: compact ? 420 : 2_000,
                    language: language,
                    lineLimit: compact ? 6 : nil)
            }
            if category == .pdf, url == nil,
               attachment.frameBase64s.isEmpty,
               AIAttachmentFileStore.originalMissing(
                   for: attachment, hasResolvedURL: false) {
                clearedNote
            }
            if let note = attachment.note,
               !note.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty,
               category == .unrecognized || !compact
                || (attachment.textContent?.isEmpty ?? true)
                    && (attachment.transcript?.isEmpty ?? true) {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var clearedNote: some View {
        Text(L10n.t("chat.attach.originalCleared", language))
            .font(.caption)
            .foregroundStyle(GlassTheme.readableSecondary)
    }
}

// MARK: - 消息内附件组（多图网格，其余纵向直接显示）

struct AIAttachmentMessageView: View {
    let attachments: [AIAttachment]
    var language: AppLanguage
    var onPreview: (AIAttachment) -> Void

    var body: some View {
        if attachments.count > 1,
           attachments.allSatisfy({ $0.kind == .image }) {
            imageGrid
        } else {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(attachments) { attachment in
                    AIAttachmentDirectView(
                        attachment: attachment, language: language,
                        onPreview: { onPreview(attachment) })
                }
            }
        }
    }

    private var imageGrid: some View {
        let cell = (AIAttachmentDirectView.messageWidth - 6) / 2
        return LazyVGrid(columns: [GridItem(.fixed(cell), spacing: 6),
                                   GridItem(.fixed(cell), spacing: 6)],
                         alignment: .trailing, spacing: 6) {
            ForEach(attachments) { attachment in
                Button {
                    onPreview(attachment)
                } label: {
                    if let base64 = attachment.base64 {
                        AIAttachmentBase64ImageView(
                            base64: base64,
                            cacheKey: "\(attachment.id.uuidString)-grid",
                            maxWidth: cell, maxHeight: cell,
                            fillSize: CGSize(width: cell, height: cell))
                            .clipShape(RoundedRectangle(cornerRadius: 14,
                                                        style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 14,
                                         style: .continuous)
                            .fill(GlassTheme.accent.opacity(0.10))
                            .frame(width: cell, height: cell)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(attachment.name)
            }
        }
        .frame(width: AIAttachmentDirectView.messageWidth,
               alignment: .trailing)
    }
}

// MARK: - 待发区附件（直接可见 + 删除）

struct AIAttachmentComposerView: View {
    let attachment: AIAttachment
    var language: AppLanguage
    var onPreview: () -> Void
    var onRemove: () -> Void

    var body: some View {
        AIAttachmentDirectView(attachment: attachment, language: language,
                               compact: true, onPreview: onPreview)
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .background(Circle().fill(Color.white.opacity(0.85)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("chat.attach.remove", language))
            }
    }
}
