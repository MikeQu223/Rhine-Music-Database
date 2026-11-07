package rhine.music.database

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import rhine.music.database.node.NodeHost

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 在 Dart entrypoint 之前挂上 MethodChannel/EventChannel；不做 Activity 方向的任何固定。
        NodeHost.attach(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }
}
