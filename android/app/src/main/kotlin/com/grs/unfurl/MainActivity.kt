package com.grs.unfurl

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.Future

class MainActivity : FlutterActivity() {
    private lateinit var channel: MethodChannel
    private lateinit var storage: Storage
    private lateinit var sources: Sources
    private lateinit var speech: Speech
    private lateinit var explorer: Explorer
    private lateinit var comics: Comics
    private var pending: MethodChannel.Result? = null
    private var pendingIntent: Future<Map<String, Any?>?>? = null

    /** Provider calls (queries, opening descriptors) are IPC and may be slow: never on the main thread. */
    private val io = Executors.newFixedThreadPool(4)
    private var volumeKeys = false
    private var lastVolumeKey = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        sources = Sources(this)
        storage = Storage(this)
        super.onCreate(savedInstanceState)
        paintLaunchWindow()
        // A file opens only on a fresh launch. Android hands a recreated or
        // restored activity, and a task brought back from Recents or the
        // launcher after the process was killed, the intent that first started
        // it; taking that as new would open the same file again by itself.
        val fromHistory = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        pendingIntent = if (savedInstanceState == null && !fromHistory) describeLater(intent) else null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        speech = Speech(this) { method, args -> runOnUiThread { channel.invokeMethod(method, args) } }
        channel = MethodChannel(messenger, "unfurl/platform")
        channel.setMethodCallHandler(::handle)
        Scanner(this).register(messenger)
        explorer = Explorer(this).also { it.register(messenger) }
        comics = Comics(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // The referrer is this intent's own only while this runs.
        val from = referrer?.host
        work { describe(intent, from)?.let { m -> runOnUiThread { channel.invokeMethod("intent", m) } } }
    }

    override fun onDestroy() {
        io.shutdown()
        if (::speech.isInitialized) speech.shutdown()
        if (::comics.isInitialized) comics.shutdown()
        super.onDestroy()
    }

    /** Volume keys turn pages while a reader asks for them; otherwise they set the volume. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (volumeKeys && (code == KeyEvent.KEYCODE_VOLUME_UP || code == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            // A held key repeats every 400 ms (board 6, V6 `volumeKeys.repeatMs`).
            if (event.action == KeyEvent.ACTION_DOWN && (event.repeatCount == 0 || event.eventTime - lastVolumeKey >= 400)) {
                lastVolumeKey = event.eventTime
                channel.invokeMethod("volumeKey", if (code == KeyEvent.KEYCODE_VOLUME_DOWN) 1 else -1)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method.startsWith("comic") && comics.handle(call, result)) return
        try {
            when (call.method) {
                "pickFile" -> {
                    takePending(result)
                    val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                    call.argument<List<String>>("mimes")?.let { pick.putExtra(Intent.EXTRA_MIME_TYPES, it.toTypedArray()) }
                    call.argument<String>("initial")?.let { pick.putExtra(DocumentsContract.EXTRA_INITIAL_URI, Sources.documentUri(it)) }
                    startActivityForResult(pick, PICK_FILE)
                }
                "pickFolder" -> {
                    takePending(result)
                    val pick = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(TREE_FLAGS)
                    // The picker opens there (Android 8 and later).
                    call.argument<String>("initial")?.let { pick.putExtra(DocumentsContract.EXTRA_INITIAL_URI, Sources.documentUri(it)) }
                    startActivityForResult(pick, PICK_FOLDER)
                }
                "releaseFolder" -> answer(result) { storage.release(call.argument<String>("uri")!!) }
                "releaseFile" -> answer(result) { storage.releaseFile(call.argument<String>("uri")!!) }
                "persistedFolders" -> answer(result) { contentResolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri.toString() } }
                "stat" -> answer(result) { storage.stat(Uri.parse(call.argument<String>("uri")!!)) }
                "openFd" -> answer(result) { storage.openFd(Uri.parse(call.argument<String>("uri")!!)) }
                "closeFd" -> answer(result) { storage.closeFd(call.argument<Int>("fd")!!) }
                "probeFile" -> answer(result) { sources.probe(Uri.parse(call.argument<String>("uri")!!), call.argument<String>("docId")) }
                "fileInFolder" -> result.success(sources.inTree(Uri.parse(call.argument<String>("tree")!!), call.argument<String>("docId")!!))
                "openFolder" -> result.success(launch(sources.folderIntent(call.argument<String>("docId")!!)))
                "hasAllFilesAccess" -> result.success(explorer.hasAccess())
                "requestAllFilesAccess" -> result.success(explorer.requestAccess())
                "volumes" -> result.success(explorer.volumes())
                "quickAccess" -> result.success(explorer.quickAccess())
                "mediaGeneration" -> result.success(Scanner.generation(this))
                "memoryClass" -> result.success((getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager).memoryClass)
                "deviceMemory" -> {
                    val am = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                    val info = android.app.ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
                    result.success(mapOf("totalMb" to (info.totalMem / (1024 * 1024)).toInt(), "lowRam" to am.isLowRamDevice))
                }
                "listStart" -> {
                    explorer.start(
                        call.argument<Int>("id")!!,
                        call.argument<String>("path")!!,
                        call.argument<String>("sort") ?: "name",
                        call.argument<Boolean>("hidden") ?: false,
                    )
                    result.success(null)
                }
                "listCancel" -> result.success(explorer.cancel(call.argument<Int>("id")!!))
                "folderSummary" -> explorer.summaryAsync(
                    call.argument<String>("path")!!,
                    call.argument<List<String>>("readable")!!.toSet(),
                ) { result.success(it) }
                "takeIntent" -> {
                    val launched = pendingIntent
                    pendingIntent = null
                    if (launched == null) result.success(null) else answer(result) { launched.get() }
                }
                "openWith" -> result.success(launch(Intent.createChooser(viewIntent(call), null)))
                "shareFile" -> {
                    result.success(launch(chooser(shareable(call.argument<String>("uri")!!), call.argument<String>("mime") ?: "*/*")))
                }
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")!!
                    val name = call.argument<String>("name")!!
                    // MediaStore I/O off the platform thread.
                    Thread { val uri = saveImage(bytes, name); runOnUiThread { result.success(uri) } }.start()
                }
                "shareImage" -> {
                    val file = java.io.File(call.argument<String>("path")!!)
                    val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.files", file)
                    result.success(launch(chooser(uri, "image/png")))
                }
                "shareText" -> {
                    val send = Intent(Intent.ACTION_SEND).setType("text/markdown")
                        .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                        .putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("subject"))
                    result.success(launch(Intent.createChooser(send, null)))
                }
                "appVersion" -> {
                    val info = packageManager.getPackageInfo(packageName, 0)
                    val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
                    // Split APKs add the ABI times 1000 (arm64 1.0.0+1 is 2001); show pubspec's build.
                    result.success("${info.versionName} (${code % 1000})")
                }
                "isInstalled" -> result.success(installed(call.argument<String>("package")!!))
                "openApp" -> result.success(
                    packageManager.getLaunchIntentForPackage(call.argument<String>("package")!!)?.let { launch(it) } ?: false,
                )
                "defineInMull" -> {
                    val text = call.argument<String>("text")
                    result.success(defineInMull(text) || (packageManager.getLaunchIntentForPackage(MULL)?.let { launch(it) } ?: false))
                }
                "openStore" -> {
                    val id = call.argument<String>("package")!!
                    result.success(
                        launch(Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$id"))) ||
                            launch(Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$id"))),
                    )
                }
                "openUrl" -> result.success(launch(Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")!!))))
                "email" -> result.success(
                    launch(
                        Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:${call.argument<String>("to")}"))
                            .putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("subject")),
                    ),
                )
                "ttsSettings" -> result.success(launch(Intent("com.android.settings.TTS_SETTINGS")))
                "keepScreenOn" -> {
                    if (call.argument<Boolean>("on") == true) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "lockRotation" -> {
                    requestedOrientation = if (call.argument<Boolean>("on") == true) ActivityInfo.SCREEN_ORIENTATION_LOCKED
                    else ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                    result.success(null)
                }
                "brightness" -> {
                    // -1 hands brightness back to the system.
                    window.attributes = window.attributes.apply { screenBrightness = (call.argument<Double>("value") ?: -1.0).toFloat() }
                    result.success(null)
                }
                "volumeKeys" -> { volumeKeys = call.argument<Boolean>("on") == true; result.success(null) }
                "speak" -> result.success(
                    speech.speak(call.argument<String>("text")!!, call.argument<String>("id")!!, (call.argument<Double>("volume") ?: 1.0).toFloat()),
                )
                "stopSpeaking" -> { speech.stop(); result.success(null) }
                "speechRate" -> { speech.rate = (call.argument<Double>("rate") ?: 1.0).toFloat(); result.success(null) }
                "voices" -> speech.voices { result.success(it) }
                "setVoice" -> result.success(speech.setVoice(call.argument<String>("name")))
                "preview" -> result.success(speech.preview(call.argument<String>("name")!!, call.argument<String>("text")!!))
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            // A picker that failed to start must not stay pending.
            if (pending === result) pending = null
            result.error("platform", e.message, null)
        }
    }

    /** A second picker call replaces the first: the first one's future is answered (null), never left hanging. */
    private fun takePending(result: MethodChannel.Result) {
        pending?.success(null)
        pending = result
    }

    @Deprecated("Activity results")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val result = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return result.success(null)
        when (requestCode) {
            PICK_FILE -> answer(result) {
                val kept = persist(uri)
                storage.stat(uri)?.plus("source" to sources.describe(uri, null, kept))
            }
            PICK_FOLDER -> answer(result) { storage.takeFolder(uri) }
        }
    }

    private fun viewIntent(call: MethodCall): Intent =
        Intent(Intent.ACTION_VIEW).setDataAndType(shareable(call.argument<String>("uri")!!), call.argument<String>("mime") ?: "*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

    /** Other apps get a content URI, read-only; a path from the Files tab is converted. */
    private fun shareable(uri: String): Uri {
        val parsed = Uri.parse(uri)
        return if (parsed.scheme == "file") explorer.contentUriFor(parsed.path!!) ?: parsed else parsed
    }

    override fun onResume() {
        super.onResume()
        // All-files access can change in system settings while Unfurl is away.
        if (::channel.isInitialized && ::explorer.isInitialized) channel.invokeMethod("allFilesAccess", explorer.hasAccess())
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == Explorer.REQUEST_READ) channel.invokeMethod("allFilesAccess", explorer.hasAccess())
    }

    /**
     * "Define in Mull", as Android's own selection menu does it: find Mull's
     * PROCESS_TEXT activity with a plain query (flags 0, so a filter without the
     * DEFAULT category still counts, which `resolveActivity` would miss) and start
     * it by name, in Unfurl's task, so Mull's word sheet opens over the book.
     * Then DEFINE and SEND, the older ways into Mull.
     */
    private fun defineInMull(text: String?): Boolean {
        for (action in listOf(Intent.ACTION_PROCESS_TEXT, "android.intent.action.DEFINE", Intent.ACTION_SEND)) {
            val probe = Intent(action).setType("text/plain").setPackage(MULL)
            @Suppress("DEPRECATION")
            val found = packageManager.queryIntentActivities(probe, 0).firstOrNull { it.activityInfo.exported } ?: continue
            val go = Intent(action)
                .setType("text/plain")
                .setClassName(MULL, found.activityInfo.name)
                .putExtra(Intent.EXTRA_PROCESS_TEXT, text)
                .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
                .putExtra(Intent.EXTRA_TEXT, text)
            if (launch(go)) return true
        }
        return false
    }

    /**
     * A new PNG in Pictures/Unfurl (a highlight card the reader asked to save). MediaStore
     * needs no permission for an app's own new images from Android 10; nothing existing is
     * touched. Null before Android 10 or on failure.
     */
    private fun saveImage(bytes: ByteArray, name: String): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, name)
                put(android.provider.MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(android.provider.MediaStore.Images.Media.RELATIVE_PATH, "${android.os.Environment.DIRECTORY_PICTURES}/Unfurl")
                put(android.provider.MediaStore.Images.Media.IS_PENDING, 1)
            }
            val collection = android.provider.MediaStore.Images.Media.getContentUri(android.provider.MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values) ?: return null
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
            values.clear()
            values.put(android.provider.MediaStore.Images.Media.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            uri.toString()
        } catch (_: Exception) {
            null
        }
    }

    /**
     * The share sheet for one file. The URI also rides as ClipData, so the read grant
     * reaches the chooser itself (its preview) and not only the app picked.
     */
    private fun chooser(uri: Uri, mime: String): Intent {
        val send = Intent(Intent.ACTION_SEND).setType(mime)
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = android.content.ClipData.newRawUri(null, uri)
        return Intent.createChooser(send, null).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    private fun launch(intent: Intent): Boolean = try {
        startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    private fun installed(pkg: String): Boolean = try {
        packageManager.getPackageInfo(pkg, 0)
        true
    } catch (_: Exception) {
        false
    }

    /** Runs [work] off the main thread and answers [result] on it. */
    private fun answer(result: MethodChannel.Result, job: () -> Any?) = work {
        try {
            val value = job()
            runOnUiThread { result.success(value) }
        } catch (e: Exception) {
            runOnUiThread { result.error("platform", e.message, null) }
        }
    }

    /** A job on the [io] threads; dropped once the activity is going. */
    private fun work(job: () -> Unit) {
        try {
            io.execute {
                try {
                    job()
                } catch (_: Exception) {
                    // A provider that fails is a file that can't be opened, never a crash.
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
        }
    }

    /** Keeps read access across restarts; false when the sender doesn't allow it. */
    private fun persist(uri: Uri): Boolean = try {
        contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        io.execute { storage.trimFileGrants() }
        true
    } catch (_: SecurityException) {
        false
    }

    private fun describeLater(intent: Intent?): Future<Map<String, Any?>?> {
        val from = referrer?.host
        return io.submit<Map<String, Any?>?> { describe(intent, from) }
    }

    /** An "Open with" or share arrival, as the file it names and where it came from. */
    private fun describe(intent: Intent?, from: String?): Map<String, Any?>? {
        if (intent == null) return null
        val uri: Uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
            else -> null
        } ?: return null
        if (uri.scheme != "content" && uri.scheme != "file") return null
        val kept = persist(uri)
        val stat = storage.stat(uri) ?: mapOf("uri" to uri.toString())
        return stat + mapOf("mime" to (stat["mime"] ?: intent.type), "source" to sources.describe(uri, from, kept))
    }

    /**
     * After the splash (the icon's pale ochre in every mode), until Flutter's first
     * frame, the window shows through. Paint it in the chrome surface the app cached
     * (`AppSettings.kLaunchLight` / `kLaunchDark`, which follow dynamic colour and
     * true black), so the hand-off never flashes a colour the app will not draw.
     */
    private fun paintLaunchWindow() {
        val prefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        val night = when (prefs.getString("flutter.theme.mode", "system")) {
            "light" -> false
            "dark" -> true
            else -> resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        }
        val key = if (night) "flutter.theme.launchDark" else "flutter.theme.launchLight"
        if (prefs.contains(key)) window.setBackgroundDrawable(ColorDrawable(prefs.getLong(key, 0L).toInt()))
    }

    companion object {
        const val PICK_FILE = 41
        const val PICK_FOLDER = 42
        const val MULL = "com.grs.dictionary"
        const val TREE_FLAGS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
    }
}

/** Display name of a single document, via its provider. */
fun android.content.Context.displayName(uri: Uri): String? = try {
    contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
} catch (_: Exception) {
    null
}
