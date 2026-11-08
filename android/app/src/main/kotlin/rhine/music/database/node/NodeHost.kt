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
 * - prepare() -> {root, scriptPath, workerPath, tmpDir, qqStatePath, kugouStatePath, bundleVersion, versionCode, state}
 *   注意：EXITED 是进程内终态，prepare() 会返回 runtime_exited，只能靠系统杀进程恢复。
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
    private var messenger: BinaryMessenger? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private var state = State.NOT_PREPARED
    private var prepared: PreparedRuntime? = null
    private var lastExitCode: Int? = null
    private var lastPort: Int? = null
    @Volatile private var nativeLoaded = false
    private var lastProgressAt = 0L
    private var lastProgressBytes = 0L

    /**
     * MainActivity 用 FlutterEngineCache 复用 engine，正常旋转/分屏由 manifest 的 configChanges
     * 处理、不重建 Activity；即使重建也拿到同一个 engine，BinaryMessenger 不变。
     * 重新绑定是为首次挂载以及将来 shell 换成新 engine 的情况保留的：旧通道不能继续用，
     * 否则新 engine 的 Dart 调用会无人处理（MissingPluginException），平台→Dart 事件也会继续
     * 发往旧 engine 的 sink。运行时状态（prepared/state/native）仍保留在这个 object 里，
     * 不随 Activity 重建。
     */
    fun attach(context: Context, messenger: BinaryMessenger) {
        applicationContext = context.applicationContext
        // 缓存 engine 复用时 messenger 不变；此时保留现有 EventChannel 订阅。重复 setStreamHandler
        // 会换掉 handler，而 Dart 不会因平台替换而重发 listen，事件会静默丢失。
        if (this.messenger === messenger && methodChannel != null) {
            return
        }
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        eventSink = null
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
        this.messenger = messenger
        // loadLibrary 会映射 60MB 的 libnode.so，不放在主线程；prepare 在同一个单线程
        // executor 上会等这次加载完成，因此 READY 时原生库一定已就绪。
        if (!nativeLoaded) {
            ioExecutor.execute { loadNativeLibraries() }
        }
    }

    @Synchronized
    private fun loadNativeLibraries() {
        if (nativeLoaded) return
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
            State.READY, State.RUNNING -> {
                val runtime = prepared
                if (runtime == null) {
                    result.error("not_prepared", "运行时状态异常", null)
                } else {
                    result.success(runtime.toMap() + ("state" to state.wire))
                }
                return
            }
            State.EXITED -> {
                result.error("runtime_exited", "Node 运行时已退出，需重启进程", statusMap())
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
                    result.success(runtime.toMap() + ("state" to State.READY.wire))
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
        loadNativeLibraries()
        val manifest = context.assets.open("$ASSET_ROOT/bundle.json").use { stream ->
            BundleManifest.parse(stream.readBytes().toString(Charsets.UTF_8))
        }
        val versionCode = packageVersionCode(context)
        val root = File(context.filesDir, ASSET_ROOT)
        cleanStaleDirectories(context.filesDir, root)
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

    /** staging 与旧目录做 rename 切换；失败时把旧目录放回原位，放不回也保留它供下次恢复。 */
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
            if (!previous.deleteRecursively()) {
                Log.w(TAG, "新资源已启用，但旧目录清理失败：${previous.path}")
            }
            return
        }
        if (previous.renameTo(root)) {
            throw BundleFormatException("无法启用新资源目录 ${root.path}")
        }
        // 不能删 previous：root 已不存在，它是唯一可恢复的旧 bundle；下次 prepare 会把它 rename 回 root。
        Log.e(TAG, "回滚失败，旧资源保留在 ${previous.path}，下次 prepare 会尝试恢复")
        throw BundleFormatException("无法启用新资源目录，旧资源暂存于 ${previous.path}")
    }

    /**
     * 清理崩溃残留。staging 永远是不完整产物，直接删；previous 只在 root 存在时删。
     * root 缺失说明上一次 promote 回滚失败，先把最新的 previous 恢复成 root，再清其余。
     */
    private fun cleanStaleDirectories(filesDir: File, root: File) {
        val previousDirs = ArrayList<File>()
        filesDir.listFiles()?.forEach { candidate ->
            if (!candidate.isDirectory) return@forEach
            when {
                candidate.name.startsWith(STAGING_PREFIX) -> {
                    if (candidate.deleteRecursively()) {
                        Log.i(TAG, "清理残留 staging：${candidate.name}")
                    } else {
                        Log.w(TAG, "无法清理残留 staging：${candidate.name}")
                    }
                }
                candidate.name.startsWith(PREVIOUS_PREFIX) -> previousDirs += candidate
            }
        }
        var preserved: File? = null
        if (!root.exists()) {
            val newest = previousDirs.maxByOrNull { it.lastModified() }
            if (newest != null) {
                if (newest.renameTo(root)) {
                    Log.w(TAG, "恢复上次未启用的旧资源：${newest.name}")
                    previousDirs.remove(newest)
                } else {
                    // rename 失败时绝不能把它当普通残留删掉：root 不存在，它是唯一可恢复副本。
                    preserved = newest
                    Log.e(TAG, "无法恢复旧资源，保留：${newest.path}")
                }
            }
        }
        for (directory in previousDirs) {
            if (directory == preserved || !directory.exists()) continue
            if (directory.deleteRecursively()) {
                Log.i(TAG, "清理残留 previous：${directory.name}")
            } else {
                Log.w(TAG, "无法清理残留 previous：${directory.name}")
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
        emit(
            mapOf(
                "type" to "extract-progress",
                "bytes" to copiedBytes,
                "total" to totalBytes,
            ),
        )
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val request = try {
            // 先按 Any 取再收敛：Dart 传 Double/Long/String 时不要抛 ClassCastException，
            // 否则会绕过 invalid_arguments 变成通用 error。
            val rawPort = call.argument<Any>("port") as? Number
                ?: throw IllegalArgumentException("port 必须是非空整数")
            val port = rawPort.toInt()
            // Double/Long 的 3.5 或 2^32+3 不能静默截断成合法端口。
            if (rawPort.toDouble() != port.toDouble()) {
                throw IllegalArgumentException("port 必须是整数")
            }
            val token = call.argument<Any>("token") as? String
                ?: throw IllegalArgumentException("token 必须是非空字符串")
            NodeStartRequest.parse(port, token)
        } catch (error: RuntimeException) {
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
                result.error("runtime_exited", "libnode 不能在同一进程内重启", statusMap())
                return
            }
            else -> Unit
        }

        val started = try {
            nativeStart(runtime.scriptPath, request.port, request.token)
        } catch (error: UnsatisfiedLinkError) {
            nativeLoaded = false
            state = State.FAILED
            result.error("native_unavailable", error.message, null)
            return
        }
        if (!started) {
            // nativeStart 的所有失败路径都会在创建线程前回滚 g_runtime_claimed；
            // 资源仍处于已准备状态，因此回到 READY 允许修正后重试，而不是强制重新解压。
            state = State.READY
            lastExitCode = null
            result.error("start_failed", "nativeStart 拒绝启动（详见 logcat RhineNodeHost）", null)
            return
        }
        // 只有 nativeStart 成功后才进入 RUNNING；退出回调经 mainHandler.post，
        // 必然排在本次 start() 返回之后，不会被这里的赋值覆盖。
        state = State.RUNNING
        lastExitCode = null
        lastPort = request.port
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
            "port" to lastPort,
            "bundleVersion" to runtime?.bundleVersion,
            "versionCode" to runtime?.versionCode,
            "root" to runtime?.root?.path,
            "scriptPath" to runtime?.scriptPath,
        )
    }

    private fun emit(event: Map<String, Any?>) {
        val sink = eventSink ?: return
        // 主线程直接发，避免“已在主线程又 post 一次”导致事件与 result 乱序；
        // 后台线程 post 后还要确认 sink 没被 onCancel 换掉，避免向已取消的订阅发消息。
        if (Looper.myLooper() == Looper.getMainLooper()) {
            if (eventSink === sink) sink.success(event)
        } else {
            mainHandler.post {
                if (eventSink === sink) sink.success(event)
            }
        }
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
                Log.w(TAG, "非 RUNNING 状态收到退出回调: state=$state exitCode=$exitCode")
                // 仍然记录退出码：start 失败/重复回调时 status() 不能丢这个诊断信息。
                lastExitCode = exitCode
                return@post
            }
            state = State.EXITED
            lastExitCode = exitCode
            if (exitCode == 0) {
                Log.i(TAG, "Node 运行时退出，exitCode=0")
            } else {
                Log.e(TAG, "Node 运行时异常退出，exitCode=$exitCode")
            }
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
