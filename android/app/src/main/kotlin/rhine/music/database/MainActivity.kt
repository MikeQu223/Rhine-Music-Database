package rhine.music.database

import android.content.Context
import android.os.Bundle
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import rhine.music.database.node.NodeHost

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // 必须在 super.onCreate 之前：FlutterActivity 会在 super 里安装 content view，
        // 之后设置 decorFitsSystemWindows 需要额外一次 relayout 才生效。
        // 计划 §3.7：edge-to-edge，横屏不预留黑边；不写 screenOrientation，方向完全交给系统。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
    }

    /**
     * Activity 重建（旋转/分屏/返回后重进）时复用同一个 FlutterEngine：
     * 旧实现每次新建 engine，Dart isolate 与 loopback server 随旧 engine 销毁，
     * 而 libnode 不能在同一进程内重启，运行中的 Node 就会变成孤儿。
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
