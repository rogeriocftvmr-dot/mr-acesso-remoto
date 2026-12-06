package br.com.mrsemlimites.mracessoremoto

/**
 * Handle events from flutter
 * Request MediaProjection permission
 *
 * Inspired by [droidVNC-NG] https://github.com/bk138/droidVNC-NG
 */

import ffi.FFI
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.ClipboardManager
import android.os.Bundle
import android.os.Build
import android.os.IBinder
import android.util.Log
import android.view.KeyEvent
import android.view.WindowManager
import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar
import android.media.MediaCodecList
import android.media.MediaFormat
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import android.util.DisplayMetrics
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import com.hjq.permissions.XXPermissions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

class MainActivity: FlutterActivity() {
    companion object {
        var flutterMethodChannel: MethodChannel? = null
        private var _rdClipboardManager: RdClipboardManager? = null
        val rdClipboardManager: RdClipboardManager?
            get() = _rdClipboardManager;
    }
    private val channelTag = "mChannel"
    private val logTag = "mMainActivity"
    private var mainService: MainService? = null
    private sealed class PendingPicker {
        data class ImportFiles(val result: MethodChannel.Result) : PendingPicker()
        data class ExportFile(val source: File, val result: MethodChannel.Result) : PendingPicker()
        data class ImportDirectory(val result: MethodChannel.Result) : PendingPicker()
        data class ExportFiles(
            val sources: List<File>,
            val rejected: Int,
            val result: MethodChannel.Result,
            val documentLogs: Boolean = false
        ) : PendingPicker()
    }
    private data class ExportSource(
        val file: File,
        val children: List<ExportSource>?
    )
    private val requestMediaProjectionCount = 3
    private var pendingPicker: PendingPicker? = null
    private var documentPicker: DocumentPicker? = null
    private var isAudioStart = false
    private var audioRecordHandle: AudioRecordHandle? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Log.d(logTag, "configure flutter engine")
        _rdClipboardManager = RdClipboardManager(this)
        initFlutterChannel(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        Log.d(logTag, "onResume")
        val inputService = InputService.instance
        if (inputService != null) {
            inputService.mainActivity = this
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
            val consumed = VolumeController.onVolumeUp(this)
            if (consumed) return true
        } else if (event.action == KeyEvent.ACTION_DOWN && event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
            val consumed = VolumeController.onVolumeDown(this)
            if (consumed) return true
        }
        return super.dispatchKeyEvent(event)
    }

    fun requestMediaProjection() {
        Log.d(logTag, "requestMediaProjection")
        if (mainService == null) {
            Log.d(logTag, "mainService is null, can't request media projection")
            return
        }
        mainService!!.requestScreenCapture(this)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        Log.d(logTag, "onActivityResult requestCode: $requestCode, resultCode: $resultCode")
        when (requestCode) {
            MainService.MEDIA_PROJECTION_REQUEST_CODE -> {
                Log.d(logTag, "MEDIA_PROJECTION_REQUEST_CODE")
                if (resultCode == Activity.RESULT_OK && data != null) {
                    Log.d(logTag, "MEDIA_PROJECTION_REQUEST_CODE RESULT_OK")
                    mainService?.onActivityResult(requestCode, resultCode, data)
                }
            }
            DocumentPicker.REQ_IMPORT_FILES -> {
                Log.d(logTag, "REQ_IMPORT_FILES")
                val source = pendingPicker
                pendingPicker = null
                if (source !is PendingPicker.ImportFiles) return
                val result = source.result
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val clipData = data.clipData
                    val uris = mutableListOf<Uri>()
                    if (clipData != null) {
                        for (index in 0 until clipData.itemCount) {
                            uris.add(clipData.getItemAt(index).uri)
                        }
                    } else {
                        data.data?.let { uris.add(it) }
                    }
                    val paths = documentPicker?.importFiles(this, uris) ?: emptyList()
                    val json = JSONArray()
                    paths.forEach { json.put(it) }
                    result.success(json.toString())
                } else {
                    result.success(JSONArray().toString())
                }
            }
            DocumentPicker.REQ_EXPORT_FILE -> {
                Log.d(logTag, "REQ_EXPORT_FILE")
                val source = pendingPicker
                pendingPicker = null
                if (source !is PendingPicker.ExportFile) return
                val result = source.result
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri == null) {
                        result.success(false)
                        return
                    }
                    documentPicker?.exportFile(this, source.source, uri)
                    result.success(true)
                } else {
                    result.success(false)
                }
            }
            DocumentPicker.REQ_IMPORT_DIRECTORY -> {
                Log.d(logTag, "REQ_IMPORT_DIRECTORY")
                val source = pendingPicker
                pendingPicker = null
                if (source !is PendingPicker.ImportDirectory) return
                val result = source.result
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri == null) {
                        result.success(JSONArray().toString())
                        return
                    }
                    val paths = documentPicker?.importDirectory(this, uri) ?: emptyList()
                    val json = JSONArray()
                    paths.forEach { json.put(it) }
                    result.success(json.toString())
                } else {
                    result.success(JSONArray().toString())
                }
            }
            DocumentPicker.REQ_EXPORT_FILES -> {
                Log.d(logTag, "REQ_EXPORT_FILES")
                val source = pendingPicker
                pendingPicker = null
                if (source !is PendingPicker.ExportFiles) return
                val result = source.result
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri == null) {
                        result.success(false)
                        return
                    }
                    val ok = documentPicker?.exportFiles(this, source.sources, uri, source.documentLogs) ?: false
                    result.success(ok)
                } else {
                    result.success(false)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Log.d(logTag, "onCreate")
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        documentPicker = DocumentPicker()
        val data = intent?.data
        if (data != null) {
            val deepLinkUri = data
            if (deepLinkUri.scheme == "mracessoremoto") {
                Log.d(logTag, "deep link: $deepLinkUri")
            }
        }
        FFI.setMainActivity(this)
        Log.d(logTag, "onCreate done")
    }

    override fun onDestroy() {
        Log.d(logTag, "onDestroy")
        FFI.setMainActivity(null)
        super.onDestroy()
    }

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            Log.d(logTag, "onServiceConnected")
            val service = MainService.instance
            if (service != null) {
                mainService = service
                mainService!!.activity = this@MainActivity
            } else {
                Log.d(logTag, "MainService.instance is null")
            }
        }
        override fun onServiceDisconnected(name: ComponentName?) {
            Log.d(logTag, "onServiceDisconnected")
            mainService = null
        }
    }

    private fun hasMediaProjectionPermission(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return true
        } else {
            return false
        }
    }

    private fun initFlutterChannel(flutterEngine: FlutterEngine) {
        val channelName = "mChannel"
        flutterMethodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        flutterMethodChannel?.setMethodCallHandler { call, result ->
            Log.d(channelTag, "Method call: ${call.method}")
            when (call.method) {
                "get_local_ip" -> {
                    result.success(FFI.getLocalIP())
                }
                "get_id" -> {
                    result.success(FFI.getId())
                }
                "get_is_support_multi_screen" -> {
                    result.success(false)
                }
                "init_service" -> {
                    Log.d(logTag, "Init service")
                    val activity = this
                    val intent = Intent(activity, MainService::class.java)
                    activity.bindService(
                        intent,
                        serviceConnection,
                        Context.BIND_AUTO_CREATE
                    )
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        activity.startForegroundService(intent)
                    } else {
                        activity.startService(intent)
                    }
                    result.success(true)
                }
                "stop_service" -> {
                    Log.d(logTag, "Stop service")
                    mainService?.let {
                        it.destroy()
                        result.success(true)
                    } ?: let {
                        result.success(false)
                    }
                }
                "start_session_keepalive" -> {
                    val peerId = (call.arguments as? Map<*, *>)?.get("peerId") as? String ?: ""
                    val intent = Intent(activity, OutgoingSessionService::class.java)
                        .putExtra(OutgoingSessionService.EXTRA_PEER_ID, peerId)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        activity.startForegroundService(intent)
                    } else {
                        activity.startService(intent)
                    }
                    result.success(true)
                }
                "stop_session_keepalive" -> {
                    activity.stopService(Intent(activity, OutgoingSessionService::class.java))
                    result.success(true)
                }
                "check_permission" -> {
                    val args = call.arguments as? List<*>
                    val permission = args?.getOrNull(0) as? String
                    if (permission == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    XXPermissions.with(this)
                        .permission(permission)
                        .request { permissions, allGranted ->
                            Log.d(logTag, "check_permission $permission: $allGranted")
                            result.success(allGranted)
                        }
                }
                "get_codecs" -> {
                    val supportedFormats = mutableListOf<String>()
                    val is64Bit = Build.SUPPORTED_ABIS.contains("arm64-v8a")
                    val codecList = MediaCodecList(MediaCodecList.ALL_CODECS)
                    val codecs = codecList.codecInfos
                    for (codec in codecs) {
                        if (codec.isEncoder) {
                            val supportedTypes = codec.supportedTypes
                            for (type in supportedTypes) {
                                if (type == MediaFormat.MIMETYPE_VIDEO_AVC || type == MediaFormat.MIMETYPE_VIDEO_HEVC) {
                                    val capabilities = codec.getCapabilitiesForType(type)
                                    val colorFormats = capabilities.colorFormats
                                    if (colorFormats.contains(COLOR_FormatSurface) || colorFormats.contains(COLOR_FormatYUV420SemiPlanar)) {
                                        val codecName = codec.name
                                        val isGoogle = codecName.startsWith("c2.") || codecName.startsWith("OMX.google.")
                                        val isSoftware = codecName.contains("software", ignoreCase = true) || codecName.contains("sw", ignoreCase = true)
                                        if (isGoogle || isSoftware) {
                                            supportedFormats.add(type)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    val hasH264 = supportedFormats.contains(MediaFormat.MIMETYPE_VIDEO_AVC)
                    val hasH265 = supportedFormats.contains(MediaFormat.MIMETYPE_VIDEO_HEVC)
                    val resultJson = JSONObject()
                    resultJson.put("h264", hasH264)
                    resultJson.put("h265", hasH265)
                    result.success(resultJson.toString())
                }
                "get_permission" -> {
                    val args = call.arguments as? List<*>
                    val permission = args?.getOrNull(0) as? String
                    if (permission == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val resultValue = FFI.getPermission(permission)
                    result.success(resultValue)
                }
                "set_clipboard" -> {
                    val args = call.arguments as? List<*>
                    val text = args?.getOrNull(0) as? String
                    if (text == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val clip = android.content.ClipData.newPlainText("text", text)
                    clipboardManager.setPrimaryClip(clip)
                    result.success(true)
                }
                "get_clipboard" -> {
                    val clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val clip = clipboardManager.primaryClip
                    if (clip != null && clip.itemCount > 0) {
                        result.success(clip.getItemAt(0).text.toString())
                    } else {
                        result.success("")
                    }
                }
                "get_is_active_app" -> {
                    result.success(true)
                }
                "get_is_keyboard_shown" -> {
                    result.success(false)
                }
                "set_is_keyboard_shown" -> {
                    result.success(true)
                }
                "get_is_ime_active" -> {
                    result.success(false)
                }
                "is_service_foreground" -> {
                    result.success(mainService != null)
                }
                "is_system_alert_window_allowed" -> {
                    result.success(Settings.canDrawOverlays(this))
                }
                "check_permission_is_active" -> {
                    result.success(true)
                }
                "get_is_rustdesk" -> {
                    result.success(false)
                }
                "launch_home" -> {
                    val intent = Intent(Intent.ACTION_MAIN)
                    intent.addCategory(Intent.CATEGORY_HOME)
                    intent.flags = Intent.FLAG_ACTIVITY_NEW_TASK
                    startActivity(intent)
                    result.success(true)
                }
                "request_media_projection" -> {
                    Log.d(logTag, "request_media_projection")
                    if (hasMediaProjectionPermission()) {
                        // START_ACTION: Start media projection
                        requestMediaProjection()
                        result.success(true)
                    } else {
                        Log.d(logTag, "request_media_projection: no permission")
                        result.success(false)
                    }
                }
                "start_audio" -> {
                    Log.d(logTag, "start_audio")
                    if (isAudioStart) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    if (audioRecordHandle == null) {
                        audioRecordHandle = AudioRecordHandle()
                    }
                    thread {
                        val ok = audioRecordHandle!!.start()
                        if (ok) {
                            isAudioStart = true
                        }
                        runOnUiThread {
                            result.success(ok)
                        }
                    }
                }
                "stop_audio" -> {
                    Log.d(logTag, "stop_audio")
                    audioRecordHandle?.let {
                        it.close()
                        audioRecordHandle = null
                    }
                    isAudioStart = false
                    result.success(true)
                }
                "get_virtual_display" -> {
                    result.success(null)
                }
                "get_all" -> {
                    val args = call.arguments as? List<*>
                    val paths = args?.getOrNull(0) as? List<*>
                    if (paths == null) {
                        result.success(JSONArray().toString())
                        return@setMethodCallHandler
                    }
                    val json = JSONArray()
                    for (path in paths) {
                        val file = File(path as String)
                        if (file.exists()) {
                            json.put(file.absolutePath)
                        }
                    }
                    result.success(json.toString())
                }
                "get_files" -> {
                    val args = call.arguments as? List<*>
                    val path = args?.getOrNull(0) as? String
                    if (path == null) {
                        result.success(JSONArray().toString())
                        return@setMethodCallHandler
                    }
                    val file = File(path)
                    val json = JSONArray()
                    if (file.exists() && file.isDirectory) {
                        file.listFiles()?.forEach {
                            json.put(it.absolutePath)
                        }
                    }
                    result.success(json.toString())
                }
                "import_files" -> {
                    if (pendingPicker != null) {
                        result.success(JSONArray().toString())
                        return@setMethodCallHandler
                    }
                    pendingPicker = PendingPicker.ImportFiles(result)
                    documentPicker?.importFiles(this)
                }
                "export_file" -> {
                    val args = call.arguments as? List<*>
                    val path = args?.getOrNull(0) as? String
                    if (path == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    if (pendingPicker != null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    pendingPicker = PendingPicker.ExportFile(File(path), result)
                    documentPicker?.exportFile(this, File(path))
                }
                "import_directory" -> {
                    if (pendingPicker != null) {
                        result.success(JSONArray().toString())
                        return@setMethodCallHandler
                    }
                    pendingPicker = PendingPicker.ImportDirectory(result)
                    documentPicker?.importDirectory(this)
                }
                "export_files" -> {
                    val args = call.arguments as? List<*>
                    val paths = args?.getOrNull(0) as? List<*>
                    val documentLogs = args?.getOrNull(1) as? Boolean ?: false
                    if (paths == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    if (pendingPicker != null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val files = mutableListOf<File>()
                    var rejected = 0
                    for (path in paths) {
                        val file = File(path as String)
                        if (file.exists()) {
                            files.add(file)
                        } else {
                            rejected++
                        }
                    }
                    pendingPicker = PendingPicker.ExportFiles(files, rejected, result, documentLogs)
                    documentPicker?.exportFiles(this, files, documentLogs)
                }
                else -> {
                    Log.d(channelTag, "Method not implemented: ${call.method}")
                    result.notImplemented()
                }
            }
        }
    }

    private fun canonicalAppScopedFile(file: File): File? {
        return try {
            val canonical = file.canonicalFile
            val appFiles = File(filesDir.parentFile?.absolutePath ?: return null)
            if (canonical.path.startsWith(appFiles.path)) canonical else null
        } catch (e: Exception) {
            Log.e(logTag, "canonicalAppScopedFile failed", e)
            null
        }
    }

    private fun canonicalExportSource(file: File): ExportSource? {
        return try {
            val canonical = file.canonicalFile
            if (!canonical.exists()) return null
            if (canonical.isFile) {
                ExportSource(canonical, null)
            } else if (canonical.isDirectory) {
                val children = canonical.listFiles()?.mapNotNull { canonicalExportSource(it) } ?: emptyList()
                ExportSource(canonical, children)
            } else {
                null
            }
        } catch (e: Exception) {
            Log.e(logTag, "canonicalExportSource failed", e)
            null
        }
    }

    private fun snapshotExportSource(file: File): ExportSource? {
        return canonicalExportSource(file)
    }

    private fun copyExportSourceToTree(source: ExportSource, treeUri: Uri, documentLogs: Boolean): Boolean {
        return try {
            val treeDocId = DocumentsContract.getTreeDocumentId(treeUri)
            val rootUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
            val displayName = source.file.name
            if (source.children == null) {
                copyFileToTree(source.file, rootUri, displayName)
            } else {
                val dirUri = DocumentsContract.createDocument(contentResolver, rootUri, DocumentsContract.Document.MIME_TYPE_DIR, displayName)
                if (dirUri == null) return false
                for (child in source.children) {
                    copyExportSourceToTree(child, dirUri, documentLogs)
                }
                true
            }
        } catch (e: Exception) {
            Log.e(logTag, "copyExportSourceToTree failed", e)
            false
        }
    }

    private fun treeDisplayName(uri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(uri)
            val rootUri = DocumentsContract.buildDocumentUriUsingTree(uri, docId)
            val cursor = contentResolver.query(rootUri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            cursor?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        } catch (e: Exception) {
            Log.e(logTag, "treeDisplayName failed", e)
            null
        }
    }

    private fun copyDocumentTreeToFile(treeUri: Uri, dest: File): Boolean {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            val rootUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
            copyChildrenToFile(rootUri, dest)
        } catch (e: Exception) {
            Log.e(logTag, "copyDocumentTreeToFile failed", e)
            false
        }
    }

    private fun copyChildrenToFile(dirUri: Uri, dest: File): Boolean {
        return try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(dirUri, DocumentsContract.getDocumentId(dirUri))
            val cursor = contentResolver.query(childrenUri, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE), null, null, null)
            var ok = true
            cursor?.use {
                while (it.moveToNext()) {
                    val childId = it.getString(0)
                    val childName = it.getString(1)
                    val mimeType = it.getString(2)
                    val childUri = DocumentsContract.buildDocumentUriUsingTree(dirUri, childId)
                    val childDest = safeDestinationChild(dest, childName) ?: continue
                    if (mimeType == DocumentsContract.Document.MIME_TYPE_DIR) {
                        childDest.mkdirs()
                        if (!copyChildrenToFile(childUri, childDest)) ok = false
                    } else {
                        if (!copyDocumentToFile(childUri, childDest)) ok = false
                    }
                }
            }
            ok
        } catch (e: Exception) {
            Log.e(logTag, "copyChildrenToFile failed", e)
            false
        }
    }

    private fun safeDestinationChild(dest: File, name: String): File? {
        return try {
            val child = File(dest, name).canonicalFile
            val parent = dest.canonicalFile
            if (child.path.startsWith(parent.path + File.separator)) child else null
        } catch (e: Exception) {
            Log.e(logTag, "safeDestinationChild failed", e)
            null
        }
    }

    private fun copyDocumentToFile(uri: Uri, dest: File): Boolean {
        return try {
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(dest).use { output ->
                    input.copyTo(output)
                }
            } != null
        } catch (e: Exception) {
            Log.e(logTag, "copyDocumentToFile failed", e)
            false
        }
    }

    private fun copyFileToTree(file: File, treeUri: Uri, displayName: String): Boolean {
        return try {
            val mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension) ?: "application/octet-stream"
            val docUri = DocumentsContract.createDocument(contentResolver, treeUri, mimeType, displayName)
            if (docUri == null) return false
            contentResolver.openOutputStream(docUri)?.use { output ->
                FileInputStream(file).use { input ->
                    input.copyTo(output)
                }
            } != null
        } catch (e: Exception) {
            Log.e(logTag, "copyFileToTree failed", e)
            false
        }
    }

    private fun copyDirToTree(dir: File, treeUri: Uri): Boolean {
        return try {
            val dirUri = DocumentsContract.createDocument(contentResolver, treeUri, DocumentsContract.Document.MIME_TYPE_DIR, dir.name)
            if (dirUri == null) return false
            var ok = true
            dir.listFiles()?.forEach { child ->
                if (child.isDirectory) {
                    if (!copyDirToTree(child, dirUri)) ok = false
                } else {
                    if (!copyFileToTree(child, dirUri, child.name)) ok = false
                }
            }
            ok
        } catch (e: Exception) {
            Log.e(logTag, "copyDirToTree failed", e)
            false
        }
    }

    private fun findChildDocId(parentUri: Uri, displayName: String): String? {
        return try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(parentUri, DocumentsContract.getDocumentId(parentUri))
            val cursor = contentResolver.query(childrenUri, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            cursor?.use {
                while (it.moveToNext()) {
                    if (it.getString(1) == displayName) return it.getString(0)
                }
                null
            }
        } catch (e: Exception) {
            Log.e(logTag, "findChildDocId failed", e)
            null
        }
    }

    private fun childColumns(uri: Uri): Array<String> {
        return arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
    }

    private fun displayName(uri: Uri): String? {
        return try {
            val cursor = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            cursor?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        } catch (e: Exception) {
            Log.e(logTag, "displayName failed", e)
            null
        }
    }

    private fun setCodecInfo() {
        val codecList = MediaCodecList(MediaCodecList.ALL_CODECS)
        val codecs = codecList.codecInfos
        for (codec in codecs) {
            if (codec.isEncoder) {
                Log.d(logTag, "codec: ${codec.name}")
            }
        }
    }

    private fun onVoiceCallStarted() {
        Log.d(logTag, "onVoiceCallStarted")
    }

    private fun onVoiceCallClosed() {
        Log.d(logTag, "onVoiceCallClosed")
    }

    override fun onStop() {
        super.onStop()
        Log.d(logTag, "onStop")
    }

    override fun onStart() {
        super.onStart()
        Log.d(logTag, "onStart")
    }
}
