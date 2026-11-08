package rhine.music.database

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import rhine.music.database.node.NodeHost

/**
 * 播放通知与 UI 必须共用同一个 FlutterEngine：audio_service 的 Service 通过
 * AudioServicePlugin 缓存的 audio_service_engine 找 Dart isolate，Activity 若自己
 * provideFlutterEngine，插件会再建一个 engine 并因 messenger 不一致拒绝所有调用。
 * 因此这里继承 AudioServiceActivity，且刻意不覆盖 provideFlutterEngine。
 */
class MainActivity : AudioServiceActivity() {
    private var notificationPermissionChannel: MethodChannel? = null
    private val pendingNotificationPermissionResults =
        mutableListOf<MethodChannel.Result>()
    private var notificationPermissionRequestInFlight = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 必须放在 super.onCreate 之后：FlutterActivity 会在 super 末尾重设
        // systemUiVisibility（API 24-29 上会清掉 LAYOUT_HIDE_NAVIGATION），
        // 提前调用会让三键导航栏不进入 edge-to-edge。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // 与 native 03dda999 的系统栏口径一致：仅 API 29+ 导航栏透明（系统会为
            // 三键导航提供对比度兜底）；状态栏保留 Flutter 默认，API 24-28 继续使用
            // 主题色，避免浅色内容上系统栏按钮不可见。
            @Suppress("DEPRECATION")
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // API 28-34 默认 DEFAULT，刘海屏横屏会 letterbox；shortEdges 允许内容进入刘海区。
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
    }

    /** engine 由 audio_service 的缓存持有，不能随 Activity 销毁；否则通知服务会拿到失效实例。 */
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // AudioServiceActivity.provideFlutterEngine 返回 AudioServicePlugin 缓存的同一个
        // engine（首次由插件新建并登记在 audio_service_engine 下），Activity 重建也复用它，
        // 所以这里不再新建或另存 engine；NodeHost 的 native 句柄因此不会随 Activity 重建而
        // 变成孤儿。NodeHost.attach 对同一 messenger 是幂等的。
        NodeHost.attach(applicationContext, flutterEngine.dartExecutor.binaryMessenger)

        // audio_service 0.18.19 不申请 Android 13+ 通知权限；由 Activity 统一处理，
        // 同一时刻只弹一次系统框，重复请求共享第一次结果。
        notificationPermissionChannel?.setMethodCallHandler(null)
        // 同一 Activity 重复 configure 时，旧 channel 的等待结果不能再挂起。
        completeNotificationPermission(false)
        notificationPermissionChannel =
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                NOTIFICATION_PERMISSION_CHANNEL,
            ).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "requestNotificationPermission" ->
                            requestNotificationPermission(result)
                        else -> result.notImplemented()
                    }
                }
            }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        if (isFinishing || isDestroyed) {
            // Activity 正在退出时系统不会再弹框，立即回包避免 Dart future 挂起。
            result.success(false)
            return
        }
        pendingNotificationPermissionResults.add(result)
        if (notificationPermissionRequestInFlight) {
            // 系统权限框已在前台，后来的调用共享同一次结果。
            return
        }
        notificationPermissionRequestInFlight = true
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_PERMISSION_REQUEST,
            )
        } catch (_: RuntimeException) {
            // 个别生命周期窗口会拒绝 requestPermissions；降级为未授权，播放不受影响。
            completeNotificationPermission(false)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        completeNotificationPermission(granted)
    }

    override fun onDestroy() {
        // Activity 重建/退出时不能让等待中的 Dart future 永远挂起；拒绝只隐藏通知，
        // 已经开始的播放不会被中断。
        completeNotificationPermission(false)
        notificationPermissionChannel?.setMethodCallHandler(null)
        notificationPermissionChannel = null
        super.onDestroy()
    }

    private fun completeNotificationPermission(granted: Boolean) {
        notificationPermissionRequestInFlight = false
        if (pendingNotificationPermissionResults.isEmpty()) return
        val results = pendingNotificationPermissionResults.toList()
        pendingNotificationPermissionResults.clear()
        for (result in results) {
            try {
                result.success(granted)
            } catch (_: Exception) {
                // engine 已分离时回包会失败；权限结果本身已无消费者。
            }
        }
    }

    companion object {
        private const val NOTIFICATION_PERMISSION_CHANNEL =
            "rhine.music.database/notification_permission"
        private const val NOTIFICATION_PERMISSION_REQUEST = 9001
    }
}
