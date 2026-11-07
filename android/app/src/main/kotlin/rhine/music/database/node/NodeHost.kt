package rhine.music.database.node

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.Keep
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Android 侧的 Node 运行时宿主：解压 assets/node 到 filesDir/node，启动 libnode，并把生命周期事件回给 Dart。
 *
 * 线程模型：资源准备在单独的单线程 executor 上做；MethodChannel 回调、EventChannel 发射和
 * JNI 的 onRuntimeExited 回调都切回主线程。nativeStart 只创建 runtime 线程，不阻塞主线程。
 *
 * 协议（与 Dart 的 NodeHost 客户端对应）：
 * - prepare() -> {root, scriptPath, workerPath, tmpDir, qqStatePath, kugouStatePath, bundleVersion, versionCode}
 * - start({port: Int, token: String}) -> true；其余 env（TMPDIR、device state、edition）由 Dart 组装
 * - status() -> {state, nativeLoaded, nativeRunning, lastExitCode, ...}
 * - EventChannel: prepare-started / extract-progress / prepare-finished / prepare-failed /
 *   runtime-started / runtime-exited
 */
@Keep
object NodeHost : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    const val METHOD_CHANNEL = "rhine.music.database/nodehost"
    const val EVENT_CHANNEL = "rhine.music.database/nodehost/events"

    private const val TAG = "RhineNodeHost"
    private const val ASSET_ROOT = "node"
    private const val STAGING_PREFIX = "node.staging-"
    private const val PREVIOUS_PREFIX = "node.previous-"
    private const val PROGRESS_INTERVAL_MS = 100L

    private enum class State(val wire: String) {
        NOT_PREPARED("not_prepared"),
        PREPARING("preparing"),
        READY("ready"),
        RUNNING("running"),
        EXITED("exited"),
        FAILED("failed"),
    }

    private data class PreparedRuntime(
        val root: File,
        val scriptPath: String,
        val workerPath: String,
        val tmpDir: String,
        val qqStatePath: String,
        val kugouStatePath: String,
        val bundleVersion: String,
        val versionCode: Long,
    ) {
        fun toMap(): Map<String, Any> = mapOf(
            "root" to root.path,
            "scriptPath" to scriptPath,
            "workerPath" to workerPath,
            "tmpDir" to tmpDir,
            "qqStatePath" to qqStatePath,
            "kugouStatePath" to kugouStatePath,
            "bundleVersion" to bundleVersion,
            "versionCode" to versionCode,
        )
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "rhine-nodehost")
    }

    private var applicationContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var state = State.NOT_PREPARED
    private var prepared: PreparedRuntime? = null
    private var lastExitCode: Int? = null
    private var nativeLoaded = false
    private var lastProgressAt = 0L
    private var lastProgressBytes = 0L

    /** 幂等；MainActivity.configureFlutterEngine 调用一次。 */
    fun attach(context: Context, messenger: BinaryMessenger) {
        if (methodChannel != null) return
        applicationContext = context.applicationContext
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
        loadNativeLibraries()
    }

    private fun loadNativeLibraries() {
        try {
            // libnode 必须先加载，nodehost 的 DT_NEEDED 才有确定来源；顺序反了报错信息会很含糊。
            System.loadLibrary("node")
            System.loadLibrary("nodehost")
            nativeLoaded = true
            Log.i(TAG, "libnode 与 nodehost 已加载")
        } catch (error: UnsatisfiedLinkError) {
            nativeLoaded = false
            Log.e(TAG, "原生库加载失败；先运行 scripts/prepare-flutter-android-bundle.cjs 并构建 APK", error)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepare" -> prepare(result)
            "start" -> start(call, result)
            "status" -> result.success(statusMap())
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun prepare(result: MethodChannel.Result) {
        val context = applicationContext
        if (context == null) {
            result.error("not_attached", "NodeHost.attach 尚未调用", null)
            return
        }
        when (state) {
            State.PREPARING -> {
                result.error("busy", "资源解压进行中", null)
                return
            }
            State.RUNNING, State.EXITED -> {
                val runtime = prepared
                if (runtime == null) {
                    result.error("not_prepared", "运行时状态异常", null)
                } else {
                    result.success(runtime.toMap())
                }
                return
            }
            else -> Unit
        }

        state = State.PREPARING
        lastProgressAt = 0L
        lastProgressBytes = 0L
        emit(mapOf("type" to "prepare-started"))
        ioExecutor.execute {
            val outcome = runCatching { prepareBlocking(context) }
            mainHandler.post {
                outcome.onSuccess { runtime ->
                    prepared = runtime
                    state = State.READY
                    emit(
                        mapOf(
                            "type" to "prepare-finished",
                            "bundleVersion" to runtime.bundleVersion,
                        ),
                    )
                    result.success(runtime.toMap())
                }.onFailure { error ->
                    state = State.FAILED
                    Log.e(TAG, "资源准备失败", error)
                    emit(
                        mapOf(
                            "type" to "prepare-failed",
                            "message" to (error.message ?: error.javaClass.simpleName),
                        ),
                    )
                    result.error("prepare_failed", error.message ?: "资源准备失败", null)
                }
            }
        }
    }

    private fun prepareBlocking(context: Context): PreparedRuntime {
        val manifest = context.assets.open("$ASSET_ROOT/bundle.json").use { stream ->
            BundleManifest.parse(stream.readBytes().toString(Charsets.UTF_8))
        }
        val versionCode = packageVersionCode(context)
        val root = File(context.filesDir, ASSET_ROOT)
        cleanStaleDirectories(context.filesDir)
        if (NodeBundle.isCurrent(root, manifest, versionCode)) {
            Log.i(TAG, "bundle 已是最新: ${manifest.bundleVersion} / $versionCode")
        } else {
            extract(context, manifest, root, versionCode)
        }
        // 与 Qt 的 resources 布局一致：worker 在 MusicBridge/ 下，data/ 与 modules/ 是它的兄弟目录，
        // 上游模块用 __dirname 相对定位这些文件，所以不能把 worker 直接摊在 root 下。
        val script = File(root, "MusicBridge/ios-runtime.cjs")
        val worker = File(root, "MusicBridge/worker.cjs")
        if (!script.isFile || !worker.isFile) {
            throw BundleFormatException("bundle 缺少 MusicBridge/ios-runtime.cjs 或 MusicBridge/worker.cjs")
        }
        val tmpDir = File(context.cacheDir, "node-tmp").apply { mkdirs() }
        return PreparedRuntime(
            root = root,
            scriptPath = script.path,
            workerPath = worker.path,
            tmpDir = tmpDir.path,
            qqStatePath = File(context.filesDir, "qq-device-state.json").path,
            kugouStatePath = File(context.filesDir, "kugou-device-state.json").path,
            bundleVersion = manifest.bundleVersion,
            versionCode = versionCode,
        )
    }

    private fun extract(context: Context, manifest: BundleManifest, root: File, versionCode: Long) {
        val staging = File(context.filesDir, STAGING_PREFIX + UUID.randomUUID())
        if (staging.exists()) staging.deleteRecursively()
        if (!staging.mkdirs()) {
            throw BundleFormatException("无法创建解压目录 ${staging.path}")
        }
        try {
            NodeBundle.copy(
                manifest = manifest,
                open = { path -> context.assets.open("$ASSET_ROOT/$path") },
                target = staging,
                onProgress = { copied, total -> reportProgress(copied, total) },
            )
            NodeBundle.writeStamp(staging, NodeBundle.stampFor(manifest, versionCode))
            promote(staging, root)
            Log.i(TAG, "bundle 解压完成: ${manifest.bundleVersion} -> ${root.path}")
        } catch (error: Throwable) {
            staging.deleteRecursively()
            throw error
        }
    }

    /** staging 与旧目录做 rename 切换；失败时尽量把旧目录放回原位。 */
    private fun promote(staging: File, root: File) {
        if (!root.exists()) {
            if (!staging.renameTo(root)) {
                throw BundleFormatException("无法启用解压目录 ${root.path}")
            }
            return
        }
        val previous = File(root.parentFile, PREVIOUS_PREFIX + UUID.randomUUID())
        if (!root.renameTo(previous)) {
            throw BundleFormatException("无法移走旧资源目录 ${root.path}")
        }
        if (staging.renameTo(root)) {
            previous.deleteRecursively()
            return
        }
        if (!previous.renameTo(root)) {
            Log.e(TAG, "回滚失败，旧资源保留在 ${previous.path}")
        }
        throw BundleFormatException("无法启用新资源目录 ${root.path}")
    }

    private fun cleanStaleDirectories(filesDir: File) {
        filesDir.listFiles()?.forEach { candidate ->
            if (!candidate.isDirectory) return@forEach
            if (!candidate.name.startsWith(STAGING_PREFIX) &&
                !candidate.name.startsWith(PREVIOUS_PREFIX)
            ) {
                return@forEach
            }
            if (candidate.deleteRecursively()) {
                Log.i(TAG, "清理残留目录 ${candidate.name}")
            } else {
                Log.w(TAG, "无法清理残留目录 ${candidate.name}")
            }
        }
    }

    private fun reportProgress(copiedBytes: Long, totalBytes: Long) {
        val now = System.currentTimeMillis()
        if (copiedBytes < totalBytes && now - lastProgressAt < PROGRESS_INTERVAL_MS) {
            return
        }
        if (copiedBytes == lastProgressBytes) return
        lastProgressAt = now
        lastProgressBytes = copiedBytes
        mainHandler.post {
            emit(
                mapOf(
                    "type" to "extract-progress",
                    "bytes" to copiedBytes,
                    "total" to totalBytes,
                ),
            )
        }
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val request = try {
            NodeStartRequest.parse(call.argument<Int>("port"), call.argument<String>("token"))
        } catch (error: IllegalArgumentException) {
            result.error("invalid_arguments", error.message, null)
            return
        }
        val runtime = prepared
        if (runtime == null || state == State.NOT_PREPARED || state == State.PREPARING ||
            state == State.FAILED
        ) {
            result.error("not_prepared", "先成功调用 prepare", null)
            return
        }
        if (!nativeLoaded) {
            result.error("native_unavailable", "libnode/nodehost 未加载", null)
            return
        }
        when (state) {
            State.RUNNING -> {
                result.error("already_running", "Node 运行时已在运行", null)
                return
            }
            State.EXITED -> {
                result.error("runtime_exited", "libnode 不能在同一进程内重启", lastExitCode)
                return
            }
            else -> Unit
        }

        state = State.RUNNING
        lastExitCode = null
        val started = try {
            nativeStart(runtime.scriptPath, request.port, request.token)
        } catch (error: UnsatisfiedLinkError) {
            nativeLoaded = false
            state = State.FAILED
            result.error("native_unavailable", error.message, null)
            return
        }
        if (!started) {
            state = State.FAILED
            result.error("start_failed", "nativeStart 拒绝启动（详见 logcat RhineNodeHost）", null)
            return
        }
        emit(mapOf("type" to "runtime-started", "port" to request.port))
        result.success(true)
    }

    private fun statusMap(): Map<String, Any?> {
        val runtime = prepared
        return mapOf(
            "state" to state.wire,
            "nativeLoaded" to nativeLoaded,
            "nativeRunning" to runCatching { nativeLoaded && nativeIsRunning() }.getOrDefault(false),
            "lastExitCode" to lastExitCode,
            "bundleVersion" to runtime?.bundleVersion,
            "versionCode" to runtime?.versionCode,
            "root" to runtime?.root?.path,
            "scriptPath" to runtime?.scriptPath,
        )
    }

    private fun emit(event: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post { sink.success(event) }
    }

    private fun packageVersionCode(context: Context): Long {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }

    /** C++ 侧在 runtime 线程退出时调用；必须 @Keep 防止 release 混淆改掉 JNI 回调名。 */
    @Keep
    @JvmStatic
    fun onRuntimeExited(exitCode: Int) {
        mainHandler.post {
            if (state != State.RUNNING) {
                Log.w(TAG, "忽略非预期退出回调: state=$state exitCode=$exitCode")
                return@post
            }
            state = State.EXITED
            lastExitCode = exitCode
            Log.e(TAG, "Node 运行时退出，exitCode=$exitCode")
            emit(mapOf("type" to "runtime-exited", "code" to exitCode))
        }
    }

    // 实例 native 方法：Kotlin object 的单例就是 receiver，JNI 第二个参数是 jobject。
    // 不用 @JvmStatic 是为了避免 static 桥接与 native 声明叠加时的签名歧义。
    // @Keep 防止 R8 改名后 JNI 找不到符号。
    @Keep
    external fun nativeStart(scriptPath: String, port: Int, token: String): Boolean

    @Keep
    external fun nativeIsRunning(): Boolean
}
