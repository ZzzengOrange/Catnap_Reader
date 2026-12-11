package com.zeng0range.catnap

import android.app.Activity
import android.content.ComponentCallbacks2
import android.content.Intent
import androidx.core.content.FileProvider
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    // 由 Activity 自己持有：它需要被 onKeyDown 直接调用，不能只挂在 Flutter 的插件注册表上。
    private val volumeControlPlugin = VolumeControlPlugin()

    private companion object {
        /** 与 Dart 侧 ExternalOpenService 里的字符串必须完全一致 */
        const val CHANNEL = "catnap/external_open"

        /** 备份的原生通道（与 BackupBridge.channelName 一致） */
        const val BACKUP_CHANNEL = "catnap/backup"

        /** SAF 目录选择器的请求码 */
        const val REQ_PICK_BACKUP = 4301

        /** 文件夹导入的目录选择请求码 */
        const val REQ_PICK_FOLDER = 4302

        /** getInitialFile / onExternalFile 的载荷键 */
        const val KEY_PATH = "path"
        const val KEY_NAME = "name"
    }

    private var externalOpenChannel: MethodChannel? = null

    /** 内存压力通道：把 onTrimMemory 的级别原样转给 Dart */
    private var memoryChannel: MethodChannel? = null

    /** 分享通道：原生 ACTION_SEND，避免 share_plus 与 file_picker 的 win32 依赖冲突 */
    private var shareChannel: MethodChannel? = null

    /** 屏幕常亮通道：FLAG_KEEP_SCREEN_ON，避免 wakelock_plus 的 Gradle 兼容问题 */
    private var screenChannel: MethodChannel? = null

    /** 文件夹导入通道：SAF 选目录 → 递归扫描 → 只复制 .epub 到缓存 */
    private var folderChannel: MethodChannel? = null
    private var folderPickResult: MethodChannel.Result? = null


    /** 等待 SAF 选择结果的 Dart 调用（同一时刻只允许一个） */
    private var backupPickResult: MethodChannel.Result? = null

    /** 冷启动时暂存的结果，等 Dart 主动来「领」（Dart 的 handler 可能还没注册好） */
    private var initialPayload: Map<String, String>? = null

    /** 系统内存压力：只做转发，释放策略由渲染层决定（见 FrameRenderer.releaseMemory）。 */
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val name = when (level) {
            ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> "UI_HIDDEN"
            ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE -> "RUNNING_MODERATE"
            ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> "RUNNING_LOW"
            ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> "RUNNING_CRITICAL"
            ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> "BACKGROUND"
            ComponentCallbacks2.TRIM_MEMORY_MODERATE -> "MODERATE"
            ComponentCallbacks2.TRIM_MEMORY_COMPLETE -> "COMPLETE"
            else -> "UNKNOWN"
        }
        memoryChannel?.invokeMethod("onTrimMemory", name)
    }

    /** 冷启动复制失败时的错误信息，同样等 Dart 来领 */
    private var initialError: String? = null

    /** 复制还在后台线程跑 —— 此时 Dart 来问了要挂起，复制完再答复 */
    private var copyInFlight = false
    private var waitingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 注册到引擎，Dart 侧的 MethodChannel / EventChannel 才通
        flutterEngine.plugins.add(volumeControlPlugin)

        folderChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "catnap/folder_import",
        )
        folderChannel?.setMethodCallHandler { call, result ->
            if (call.method == "pickFolder") {
                if (folderPickResult != null) {
                    result.error("BUSY", "已有一次文件夹选择在进行中", null)
                    return@setMethodCallHandler
                }
                folderPickResult = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                }
                try {
                    startActivityForResult(intent, REQ_PICK_FOLDER)
                } catch (e: Exception) {
                    folderPickResult = null
                    result.error("NO_PICKER", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }

        screenChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "catnap/screen",
        )
        screenChannel?.setMethodCallHandler { call, result ->
            if (call.method == "keepScreenOn") {
                val on = call.argument<Boolean>("on") ?: false
                runOnUiThread {
                    if (on) {
                        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }
                result.success(true)
            } else {
                result.notImplemented()
            }
        }

        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "catnap/share",
        )
        shareChannel?.setMethodCallHandler { call, result ->
            if (call.method == "shareFile") {
                val path = call.argument<String>("path")
                val title = call.argument<String>("title") ?: ""
                val mime = call.argument<String>("mime") ?: "application/epub+zip"
                if (path.isNullOrEmpty()) {
                    result.error("BAD_ARGS", "path is empty", null)
                    return@setMethodCallHandler
                }
                try {
                    val uri = FileProvider.getUriForFile(
                        this,
                        "$packageName.fileprovider",
                        java.io.File(path),
                    )
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = mime
                        putExtra(Intent.EXTRA_STREAM, uri)
                        putExtra(Intent.EXTRA_SUBJECT, title)
                        putExtra(Intent.EXTRA_TITLE, title)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(send, "分享书籍"))
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SHARE_FAILED", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }

        memoryChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "catnap/memory",
        )
        memoryChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                // 低端机判定：由厂商的 ro.config.low_ram 决定，不能只看 RAM 大小。
                "isLowRamDevice" -> {
                    val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                    result.success(am.isLowRamDevice)
                }
                "memoryClass" -> {
                    val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                    result.success(am.memoryClass)
                }
                else -> result.notImplemented()
            }
        }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Dart 侧启动后来「领」冷启动的文件；
                "getInitialFile" -> {
                    val err = initialError
                    when {
                        err != null -> {
                            initialError = null
                            result.error("COPY_FAILED", err, null)
                        }
                        initialPayload != null -> {
                            result.success(initialPayload)
                            initialPayload = null
                        }
                        // 后台复制还没结束：先挂起这个 result，复制完再答复。
                        copyInFlight -> waitingResult = result
                        else -> result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        externalOpenChannel = channel

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BACKUP_CHANNEL)
            .setMethodCallHandler { call, result -> handleBackupCall(call, result) }

        // ① 冷启动：本次启动可能就是为了打开某个文件
        handleExternalIntent(intent, coldStart = true)
    }

    // 备份

    private fun handleBackupCall(
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result
    ) {
        when (call.method) {
            // 把已经备好的临时目录发布到公共 Downloads
            "publishToDownloads" -> {
                val sourceDir = call.argument<String>("sourceDir")
                val relativePath = call.argument<String>("relativePath")
                if (sourceDir.isNullOrBlank() || relativePath.isNullOrBlank()) {
                    result.error("BAD_ARGS", "缺少 sourceDir 或 relativePath", null)
                    return
                }

                val source = File(sourceDir)
                // 安全：只允许发布 App 自己的缓存目录，别被拿去搬任意文件
                val allowedRoot = runCatching { cacheDir.canonicalPath }.getOrNull()
                val canonical = runCatching { source.canonicalPath }.getOrNull()
                if (
                    allowedRoot == null ||
                    canonical == null ||
                    !canonical.startsWith(allowedRoot)
                ) {
                    result.error("BAD_PATH", "只允许导出 App 缓存目录", null)
                    return
                }

                Thread {
                    try {
                        val count = BackupFiles.publishToDownloads(
                            this,
                            source,
                            relativePath
                        )
                        runOnUiThread {
                            result.success(
                                mapOf(
                                    "path" to "Download/$relativePath",
                                    "files" to count
                                )
                            )
                        }
                    } catch (t: Throwable) {
                        runOnUiThread {
                            result.error(
                                "EXPORT_FAILED",
                                t.message ?: t.javaClass.simpleName,
                                null
                            )
                        }
                    }
                }.start()
            }

            // 打开 SAF 目录选择器；
            "pickBackupFolder" -> {
                if (backupPickResult != null) {
                    result.error("BUSY", "已经有一个选择器在打开", null)
                    return
                }
                backupPickResult = result
                try {
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivityForResult(picker, REQ_PICK_BACKUP)
                } catch (t: Throwable) {
                    backupPickResult = null
                    result.error("PICK_FAILED", t.message, null)
                }
            }

            "clearImportCache" -> {
                Thread {
                    File(cacheDir, "backup_import").deleteRecursively()
                }.start()
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    /**
     * 递归扫描 SAF 目录：只复制 .epub，隐藏文件/目录、不支持格式、读不了的文件分别计数。
     * 深度上限 16 层，避免异常目录结构导致栈过深。
     */
    private fun scanFolderForEpub(treeUri: Uri, destDir: File): Map<String, Any> {
        val files = mutableListOf<Map<String, Any>>()
        var hidden = 0
        var unsupported = 0
        var unreadable = 0
        var dirs = 0

        fun walk(docId: String, depth: Int) {
            if (depth > 16) return
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            val cursor = try {
                contentResolver.query(
                    children,
                    arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_MIME_TYPE
                    ),
                    null, null, null
                )
            } catch (e: SecurityException) {
                unreadable++
                return
            }
            cursor?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: continue
                    val name = c.getString(1) ?: continue
                    val mime = c.getString(2)

                    if (name.startsWith(".")) {
                        hidden++
                        continue
                    }
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        dirs++
                        walk(id, depth + 1)
                        continue
                    }
                    if (!name.endsWith(".epub", ignoreCase = true)) {
                        unsupported++
                        continue
                    }
                    try {
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)
                        val out = File(destDir, java.util.UUID.randomUUID().toString() + ".epub")
                        val input = contentResolver.openInputStream(docUri)
                            ?: throw java.io.IOException("openInputStream 返回 null")
                        input.use { ins ->
                            out.outputStream().use { outs -> ins.copyTo(outs) }
                        }
                        files.add(
                            mapOf(
                                "name" to name,
                                "path" to out.absolutePath,
                                "size" to out.length()
                            )
                        )
                    } catch (e: Exception) {
                        unreadable++
                    }
                }
            }
        }

        walk(DocumentsContract.getTreeDocumentId(treeUri), 0)
        return mapOf(
            "cancelled" to false,
            "files" to files,
            "hidden" to hidden,
            "unsupported" to unsupported,
            "unreadable" to unreadable,
            "dirs" to dirs
        )
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?
    ) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode == REQ_PICK_FOLDER) {
            val pending = folderPickResult ?: return
            folderPickResult = null
            val treeUri = data?.data
            if (resultCode != Activity.RESULT_OK || treeUri == null) {
                pending.success(mapOf("cancelled" to true))
                return
            }
            try {
                contentResolver.takePersistableUriPermission(
                    treeUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: Exception) {
                // 部分 ROM 不给持久化授权，本次读取仍然有效
            }
            Thread {
                val base = File(cacheDir, "folder_import").apply { mkdirs() }
                base.listFiles()?.forEach { it.deleteRecursively() }
                val payload = try {
                    val r = scanFolderForEpub(treeUri, base)
                    android.util.Log.d(
                        "FolderImport",
                        "scan done files=${(r["files"] as? List<*>)?.size} hidden=${r["hidden"]} unsupported=${r["unsupported"]} unreadable=${r["unreadable"]}"
                    )
                    r
                } catch (e: SecurityException) {
                    mapOf("error" to "没有读取该文件夹的权限")
                } catch (e: Exception) {
                    mapOf("error" to (e.message ?: "读取文件夹失败"))
                }
                runOnUiThread { pending.success(payload) }
            }.start()
            return
        }

        if (requestCode != REQ_PICK_BACKUP) return

        val pending = backupPickResult ?: return
        backupPickResult = null

        val treeUri = data?.data
        if (resultCode != Activity.RESULT_OK || treeUri == null) {
            pending.success(null) // 用户取消
            return
        }

        Thread {
            try {
                // 每次选择前清掉上一次的缓存副本，避免 cache 里越堆越多
                val base = File(cacheDir, "backup_import").apply { mkdirs() }
                base.listFiles()?.forEach { it.deleteRecursively() }

                val root = File(
                    base,
                    System.currentTimeMillis().toString()
                ).apply { mkdirs() }
                val count = BackupFiles.copyTreeToCache(this, treeUri, root)
                val name = queryTreeDisplayName(treeUri)
                    ?: treeUri.lastPathSegment
                    ?: "备份"
                runOnUiThread {
                    pending.success(
                        mapOf(
                            "localPath" to root.absolutePath,
                            "displayName" to name,
                            "files" to count
                        )
                    )
                }
            } catch (t: Throwable) {
                runOnUiThread {
                    pending.error(
                        "IMPORT_READ_FAILED",
                        t.message ?: t.javaClass.simpleName,
                        null
                    )
                }
            }
        }.start()
    }

    /** SAF 树 URI 的显示名（通常是备份文件夹名） */
    private fun queryTreeDisplayName(treeUri: Uri): String? {
        return runCatching {
            val docUri = DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri)
            )
            contentResolver
                .query(
                    docUri,
                    arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                    null,
                    null,
                    null
                )
                ?.use { cursor ->
                    if (cursor.moveToFirst() && !cursor.isNull(0)) {
                        cursor.getString(0)
                    } else {
                        null
                    }
                }
        }.getOrNull()
    }

    // ② 热启动：Activity 已在栈顶，系统调这里
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // 必须调：不调的话 getIntent() 会一直返回上一个 intent
        setIntent(intent)
        handleExternalIntent(intent, coldStart = false)
    }

    // 音量键只能在 Activity 的 onKeyDown 里拦
    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeControlPlugin.processKeyDown(keyCode, event)) {
            return true // 已消费，系统不再调音量
        }
        return super.onKeyDown(keyCode, event)
    }

    // 文件关联

    private fun handleExternalIntent(intent: Intent?, coldStart: Boolean) {
        val source = extractSource(intent) ?: return

        copyInFlight = true
        // 复制是 IO，不能占主线程（epub 可能几十 MB）
        Thread {
            var payload: Map<String, String>? = null
            var error: String? = null
            try {
                payload = copyToCache(source)
            } catch (t: Throwable) {
                error = t.message ?: t.javaClass.simpleName
            }
            runOnUiThread {
                copyInFlight = false
                deliver(payload, error, coldStart)
            }
        }.start()
    }

    private fun deliver(payload: Map<String, String>?, error: String?, coldStart: Boolean) {
        if (coldStart) {
            // Dart 可能已经在等了
            val waiting = waitingResult
            waitingResult = null
            if (waiting != null) {
                if (error != null) waiting.error("COPY_FAILED", error, null)
                else waiting.success(payload)
                return
            }
            if (error != null) initialError = error else initialPayload = payload
            return
        }

        // 热启动：App 在跑，Dart 的 handler 应该已注册，直接推过去
        val channel = externalOpenChannel
        if (channel == null) {
            if (error != null) initialError = error else initialPayload = payload
            return
        }
        if (error != null) {
            channel.invokeMethod("onExternalOpenError", error)
        } else {
            channel.invokeMethod("onExternalFile", payload)
        }
    }

    /** 一次外部打开请求：原始 URI + 显示名 */
    private data class Source(val uri: Uri, val name: String?)

    /** 从 VIEW / SEND 里取 URI。 */
    private fun extractSource(intent: Intent?): Source? {
        if (intent == null) return null

        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            else -> null
        }
        if (uri == null) return null

        val name = queryDisplayName(uri)

        // 兜底校验：manifest 的 ③ 组用 mimeType="*/*" + pathPattern 匹配，这里再确认一次，避免把奇怪的东西当书导入。
        val looksLikeEpub =
            intent.type == "application/epub+zip" ||
                name?.endsWith(".epub", ignoreCase = true) == true ||
                uri.toString().endsWith(".epub", ignoreCase = true)
        if (!looksLikeEpub) return null

        return Source(uri, name)
    }

    /** content:// 的显示名要查 OpenableColumns； */
    private fun queryDisplayName(uri: Uri): String? {
        if (uri.scheme == "content") {
            runCatching {
                contentResolver
                    .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { cursor ->
                        if (cursor.moveToFirst() && !cursor.isNull(0)) {
                            return cursor.getString(0)
                        }
                    }
            }
        }
        return uri.lastPathSegment
    }

    /**
     * 把外部文件复制到 `cacheDir/incoming/`，返回 {path, name}。
     */
    private fun copyToCache(source: Source): Map<String, String> {
        val dir = File(cacheDir, "incoming").apply { mkdirs() }
        cleanupIncoming(dir)

        val rawName = source.name?.takeIf { it.isNotBlank() }
            ?: "imported_${System.currentTimeMillis()}.epub"
        // 只留最后一段，挡掉 ../ 之类的路径穿越；
        val safeName = File(rawName).name.replace(Regex("""[\\/:*?"<>|]"""), "_")
        val target = File(dir, safeName)

        if (source.uri.scheme == "file") {
            val src = File(source.uri.path ?: throw IllegalArgumentException("file URI 没有 path"))
            src.inputStream().use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
        } else {
            val input = contentResolver.openInputStream(source.uri)
                ?: throw IllegalStateException("无法打开文件流（可能没有读权限）")
            input.use { ins ->
                target.outputStream().use { out -> ins.copyTo(out) }
            }
        }

        return mapOf(KEY_PATH to target.absolutePath, KEY_NAME to safeName)
    }

    /** 顺手清掉一天前的临时文件，避免缓存目录无限增长 */
    private fun cleanupIncoming(dir: File) {
        val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
        dir.listFiles()?.forEach { f ->
            if (f.isFile && f.lastModified() < cutoff) f.delete()
        }
    }
}
