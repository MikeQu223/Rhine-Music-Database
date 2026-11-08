package rhine.music.database

import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.core.view.WindowCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import rhine.music.database.node.NodeHost

/**
 * 播放通知与 UI 必须共用同一个 FlutterEngine：audio_service 的 Service 通过
 * AudioServicePlugin 缓存的 audio_service_engine 找 Dart isolate，Activity 若自己
 * provideFlutterEngine，插件会再建一个 engine 并因 messenger 不一致拒绝所有调用。
 * 因此这里继承 AudioServiceActivity，且刻意不覆盖 provideFlutterEngine。
 */
class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 必须放在 super.onCreate 之后：FlutterActivity 会在 super 末尾重设
        // systemUiVisibility（API 24-29 上会清掉 LAYOUT_HIDE_NAVIGATION），
        // 提前调用会让三键导航栏不进入 edge-to-edge。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            // API 35+ 已强制 edge-to-edge；低版本要把系统栏画透明，否则内容会压在默认
            // 不透明导航栏下面。对比度遮罩交给系统默认策略。
            @Suppress("DEPRECATION")
            window.statusBarColor = Color.TRANSPARENT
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
    }
}
