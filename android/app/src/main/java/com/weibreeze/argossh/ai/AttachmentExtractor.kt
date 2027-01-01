package com.weibreeze.argossh.ai

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.util.Base64
import java.io.ByteArrayOutputStream

/**
 * Real attachment extraction. Nothing is faked: formats that cannot be
 * transcribed on-device (audio/video speech) say so explicitly.
 */
object AttachmentExtractor {
    private const val MAX_TEXT = 60_000
    const val MAX_BYTES = 25L * 1024 * 1024
    const val MAX_TOTAL_BYTES = 40L * 1024 * 1024
    const val MAX_COUNT = 10

    /**
     * @param maxBytes remaining budget for this file (multi-select total
     *        cap is enforced by the caller passing a shrinking budget).
     * Size is checked from the provider metadata first, then the stream
     * is read with a hard limit, so an oversized file never lands fully
     * in memory. Sensitive-named files are blocked on every channel,
     * including images.
     */
    fun extract(context: Context, uri: Uri, maxBytes: Long = MAX_BYTES): Attachment {
        var name = "附件"
        var declaredSize = -1L
        context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
            if (cursor.moveToFirst()) {
                if (idx >= 0) name = cursor.getString(idx) ?: name
                if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                    declaredSize = cursor.getLong(sizeIdx)
                }
            }
        }
        SensitiveAttachment.nameBlockReason(name)?.let { throw AiException(it) }
        val limit = minOf(MAX_BYTES, maxBytes)
        if (limit <= 0) throw AiException("附件总大小超过 ${MAX_TOTAL_BYTES / 1024 / 1024}MB 上限")
        if (declaredSize > limit) {
            throw AiException("附件 $name 超过 ${limit / 1024 / 1024}MB 上限，未读取")
        }
        val mime = context.contentResolver.getType(uri) ?: ""
        val bytes = context.contentResolver.openInputStream(uri)?.use { input ->
            try {
                LimitedReader.readLimited(input, limit, "附件 $name")
            } catch (error: LimitedReader.TooLarge) {
                throw AiException(error.message ?: "附件过大")
            }
        } ?: throw AiException("无法读取附件 $name")
        val ext = name.substringAfterLast('.', "").lowercase()
        // Budget accounting uses the actual limited-read byte count,
        // never the provider-declared size (TOCTOU-safe).
        return extractBytes(context, uri, name, mime, ext, bytes)
            .copy(sourceBytes = bytes.size.toLong())
    }

    private fun extractBytes(
        context: Context, uri: Uri, name: String, mime: String,
        ext: String, bytes: ByteArray
    ): Attachment {
        return when {
            mime.startsWith("image/") || ext in setOf("png", "jpg", "jpeg", "webp", "gif", "bmp") -> {
                val jpeg = compressImage(bytes)
                    ?: throw AiException("图片 $name 无法解码")
                Attachment(name, mime, "image", imageBase64 = jpeg,
                    note = "图片已压缩发送，需模型支持视觉；截图内容无法全筛，含密钥/密码的敏感截图请勿发送")
            }
            ext == "pdf" || mime == "application/pdf" -> extractPdf(context, uri, name, mime)
            ext in setOf("docx", "xlsx", "pptx") -> Attachment(
                name, mime, "office",
                extractedText = ZipTextExtractor.extract(bytes, MAX_TEXT),
                note = "Office 文档已抽取文本（凭据形态已脱敏）")
            ext == "epub" -> Attachment(
                name, mime, "epub",
                extractedText = ZipTextExtractor.extract(bytes, MAX_TEXT),
                note = "EPUB 已抽取文本（凭据形态已脱敏）")
            ext == "zip" -> Attachment(
                name, mime, "zip",
                extractedText = ZipTextExtractor.extract(bytes, MAX_TEXT),
                note = "zip 已列目录并抽取文本文件（敏感条目已拦截，凭据形态已脱敏）")
            mime.startsWith("video/") || ext in setOf("mp4", "mov", "mkv", "webm") ->
                extractMedia(context, uri, name, mime, video = true)
            mime.startsWith("audio/") || ext in setOf("mp3", "m4a", "wav", "ogg", "flac") ->
                extractMedia(context, uri, name, mime, video = false)
            else -> {
                val text = runCatching { bytes.toString(Charsets.UTF_8) }.getOrDefault("")
                val printable = text.count { it == '\n' || it == '\t' || it.code >= 0x20 }
                if (text.isNotEmpty() && printable * 10 >= text.length * 9) {
                    SensitiveAttachment.contentBlockReason(text)
                        ?.let { throw AiException(it) }
                    Attachment(name, mime, "text",
                        extractedText = Redactor.redact(text.take(MAX_TEXT)),
                        note = "文本已抽取（凭据形态已脱敏）")
                } else {
                    Attachment(name, mime, "file",
                        note = "二进制文件无法抽取文本，仅告知模型文件名与大小 ${bytes.size} 字节")
                }
            }
        }
    }

    private fun compressImage(bytes: ByteArray, maxDim: Int = 1568): String? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var sample = 1
        while (bounds.outWidth / sample > maxDim * 2 || bounds.outHeight / sample > maxDim * 2) {
            sample *= 2
        }
        val bitmap = BitmapFactory.decodeByteArray(
            bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample }
        ) ?: return null
        val scaled = if (maxOf(bitmap.width, bitmap.height) > maxDim) {
            val ratio = maxDim.toFloat() / maxOf(bitmap.width, bitmap.height)
            Bitmap.createScaledBitmap(
                bitmap, (bitmap.width * ratio).toInt().coerceAtLeast(1),
                (bitmap.height * ratio).toInt().coerceAtLeast(1), true)
        } else bitmap
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 82, out)
        return Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
    }

    private fun extractPdf(context: Context, uri: Uri, name: String, mime: String): Attachment {
        val fd: ParcelFileDescriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: throw AiException("无法打开 PDF $name")
        fd.use {
            PdfRenderer(it).use { renderer ->
                val pages = minOf(renderer.pageCount, 4)
                var firstImage = ""
                if (renderer.pageCount > 0) {
                    renderer.openPage(0).use { page ->
                        // Width and height both capped: a tall page must
                        // not allocate an unbounded bitmap.
                        val scale = minOf(
                            1200f / page.width.coerceAtLeast(1),
                            2400f / page.height.coerceAtLeast(1))
                        val bitmap = Bitmap.createBitmap(
                            (page.width * scale).toInt().coerceIn(1, 1200),
                            (page.height * scale).toInt().coerceIn(1, 2400),
                            Bitmap.Config.ARGB_8888)
                        bitmap.eraseColor(android.graphics.Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val out = ByteArrayOutputStream()
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
                        firstImage = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
                    }
                }
                return Attachment(
                    name, mime, "pdf",
                    extractedText = "PDF 共 ${renderer.pageCount} 页，仅渲染首图随消息发送" +
                        "（其余页本机不逐页发送，如需请拆分或转图片）。",
                    imageBase64 = firstImage,
                    note = "PDF 页图发送，需模型支持视觉")
            }
        }
    }

    private fun extractMedia(
        context: Context, uri: Uri, name: String, mime: String, video: Boolean
    ): Attachment {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(context, uri)
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            val title = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE) ?: ""
            var frame = ""
            if (video) {
                val bitmap = retriever.getFrameAtTime(
                    durationMs * 500, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (bitmap != null) {
                    val scaled = if (maxOf(bitmap.width, bitmap.height) > 1280) {
                        val ratio = 1280f / maxOf(bitmap.width, bitmap.height)
                        Bitmap.createScaledBitmap(
                            bitmap, (bitmap.width * ratio).toInt().coerceAtLeast(1),
                            (bitmap.height * ratio).toInt().coerceAtLeast(1), true)
                    } else bitmap
                    val out = ByteArrayOutputStream()
                    scaled.compress(Bitmap.CompressFormat.JPEG, 80, out)
                    frame = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
                }
            }
            Attachment(
                name, mime, if (video) "video" else "audio",
                extractedText = "时长 ${durationMs / 1000} 秒" +
                    (if (title.isNotEmpty()) "，标题：$title" else "") +
                    "。本机无语音转写引擎，音频内容未转写，不假装已识别。",
                imageBase64 = frame,
                note = if (video) "已抽关键帧，语音未转写" else "音频未转写（无本机引擎）")
        } catch (error: Exception) {
            Attachment(name, mime, if (video) "video" else "audio",
                note = "媒体元数据读取失败：${error.message}；未转写")
        } finally {
            runCatching { retriever.release() }
        }
    }
}
