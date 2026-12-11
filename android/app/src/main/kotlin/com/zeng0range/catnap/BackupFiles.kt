package com.zeng0range.catnap

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File

/**
 * 备份的"最后一段"文件搬运。
 */
object BackupFiles {

    private const val MIME_DIR = DocumentsContract.Document.MIME_TYPE_DIR

    // 导出：目录 → 公共 Downloads

    /**
     * 把 [sourceDir] 递归发布到 `Download/[relativePath]/...`。
     */
    fun publishToDownloads(
        context: Context,
        sourceDir: File,
        relativePath: String
    ): Int {
        require(sourceDir.isDirectory) { "源目录不存在：${sourceDir.absolutePath}" }
        val base = relativePath.trim('/')

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            publishViaMediaStore(context, sourceDir, base)
        } else {
            publishViaFile(sourceDir, base)
        }
    }

    /** Android 10+：MediaStore 是写 Downloads 的唯一正路。 */
    private fun publishViaMediaStore(
        context: Context,
        sourceDir: File,
        base: String
    ): Int {
        val resolver = context.contentResolver
        var count = 0

        sourceDir.walkTopDown().filter { it.isFile }.forEach { file ->
            val parent = file.parentFile
                ?.relativeTo(sourceDir)
                ?.invariantSeparatorsPath
                ?: ""
            val relativeDir = if (parent.isEmpty()) base else "$base/$parent"

            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, file.name)
                put(MediaStore.Downloads.MIME_TYPE, mimeOf(file.name))
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    Environment.DIRECTORY_DOWNLOADS + "/" + relativeDir
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }

            val uri = resolver.insert(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                values
            ) ?: throw IllegalStateException("系统拒绝创建文件：${file.name}")

            try {
                resolver.openOutputStream(uri)?.use { output ->
                    file.inputStream().use { input -> input.copyTo(output) }
                } ?: throw IllegalStateException("打不开输出流：${file.name}")

                val done = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                resolver.update(uri, done, null, null)
                count++
            } catch (t: Throwable) {
                // 写了一半的文件不要留给用户
                runCatching { resolver.delete(uri, null, null) }
                throw t
            }
        }
        return count
    }

    /** Android 9 及以下：老的外部存储写文件（需要 WRITE_EXTERNAL_STORAGE）。 */
    @Suppress("DEPRECATION")
    private fun publishViaFile(sourceDir: File, base: String): Int {
        val root = File(
            Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS
            ),
            base
        )
        var count = 0

        sourceDir.walkTopDown().forEach { entity ->
            val relative = entity.relativeTo(sourceDir).invariantSeparatorsPath
            if (relative.isEmpty()) return@forEach
            val target = File(root, relative)

            if (entity.isDirectory) {
                target.mkdirs()
            } else if (entity.isFile) {
                target.parentFile?.mkdirs()
                entity.inputStream().use { input ->
                    target.outputStream().use { output -> input.copyTo(output) }
                }
                count++
            }
        }
        return count
    }

    // 导入：SAF 树 → App 缓存

    /**
     * 把用户选中的 SAF 目录递归复制到 [destRoot]，返回复制的文件数。
     */
    fun copyTreeToCache(
        context: Context,
        treeUri: Uri,
        destRoot: File
    ): Int {
        destRoot.mkdirs()
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        return copyChildren(context, treeUri, rootDocId, destRoot)
    }

    private fun copyChildren(
        context: Context,
        treeUri: Uri,
        parentDocId: String,
        destDir: File
    ): Int {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            parentDocId
        )
        var count = 0

        context.contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE
            ),
            null,
            null,
            null
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val docId = cursor.getString(0)
                val rawName = cursor.getString(1) ?: continue
                val mime = cursor.getString(2)

                // 只留最后一段，挡掉 ../ 之类的路径穿越
                val safeName = File(rawName).name
                    .replace(Regex("""[\\/:*?"<>|]"""), "_")
                if (safeName.isEmpty() || safeName == "." || safeName == "..") {
                    continue
                }

                if (mime == MIME_DIR) {
                    val sub = File(destDir, safeName)
                    sub.mkdirs()
                    count += copyChildren(context, treeUri, docId, sub)
                } else {
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(
                        treeUri,
                        docId
                    )
                    context.contentResolver.openInputStream(docUri)?.use { input ->
                        File(destDir, safeName).outputStream().use { output ->
                            input.copyTo(output)
                        }
                        count++
                    }
                }
            }
        }
        return count
    }

    // 工具

    private fun mimeOf(name: String): String {
        val lower = name.lowercase()
        return when {
            lower.endsWith(".epub") -> "application/epub+zip"
            lower.endsWith(".json") -> "application/json"
            lower.endsWith(".jpg") || lower.endsWith(".jpeg") -> "image/jpeg"
            lower.endsWith(".png") -> "image/png"
            lower.endsWith(".webp") -> "image/webp"
            lower.endsWith(".gif") -> "image/gif"
            lower.endsWith(".bmp") -> "image/bmp"
            else -> "application/octet-stream"
        }
    }
}
