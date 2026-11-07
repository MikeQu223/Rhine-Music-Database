package rhine.music.database

import android.content.Context
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import rhine.music.database.node.NodeHost

class MainActivity : FlutterActivity() {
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

    /**
     * Activity 重建（返回后重进等；旋转/分屏由 manifest 的 configChanges 处理，不会重建）
     * 时复用同一个 FlutterEngine：旧实现每次新建 engine，Dart isolate 与 loopback server
     * 随旧 engine 销毁，而 libnode 不能在同一进程内重启，运行中的 Node 就会变成孤儿。
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        FlutterEngineCache.getInstance().get(ENGINE_ID)

    /** engine 由缓存持有，不能随 Activity 销毁；否则下一次重建会拿到已 destroy 的实例。 */
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 首次创建时缓存为空，引擎由 FlutterActivity 新建；重建时 provideFlutterEngine
        // 返回的就是同一个实例。这里只登记，绝不能 destroy 缓存里的 engine。
        FlutterEngineCache.getInstance().put(ENGINE_ID, flutterEngine)
        // 在 Dart entrypoint 之前挂上 MethodChannel/EventChannel；不做 Activity 方向的任何固定。
        NodeHost.attach(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    companion object {
        private const val ENGINE_ID = "rhine-main-engine"
    }
}
