// Flutter Android 的 Node 运行时入口。
//
// 与 Qt/src/BridgeProcessAndroid.cpp 保持同一套生命周期：Kotlin 只负责把脚本路径、
// loopback 端口和一次性令牌交进来；真正的 JS 运行时在一条 8 MiB 栈的 pthread 上跑
// node::Start，argv 由本文件持有到 node::Start 返回。libnode.so 是 nodejs-mobile
// v18.20.4 的预编译产物，Gradle/CMake 只链接、不重编。

#include <android/log.h>
#include <jni.h>
#include <pthread.h>

#include <atomic>
#include <cstddef>
#include <cstring>
#include <exception>
#include <new>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

namespace node {
// nodejs-mobile 的 libnode.so 只导出 C++ 符号 node::Start(int, char**)，
// 没有 iOS 的 node_start 包装（见 Qt/src/BridgeProcessAndroid.cpp）。
int Start(int argc, char *argv[]);
}  // namespace node

namespace {

constexpr char kLogTag[] = "RhineNodeHost";
constexpr std::size_t kRuntimeStackBytes = 8U * 1024U * 1024U;
constexpr int kRuntimeArgc = 4;

JavaVM *g_java_vm = nullptr;
jclass g_node_host_class = nullptr;
jmethodID g_runtime_exited = nullptr;

// node::Start 只能成功一次：libnode 的 platform/isolate 初始化不可重入。
std::atomic<bool> g_runtime_claimed{false};
std::atomic<bool> g_runtime_running{false};

struct RuntimeStart {
    std::string script_path;
    std::string port;
    std::string token;
    // "node\0<script>\0<port>\0<token>\0"；argv 指向这块内存，
    // 生命周期覆盖整个 node::Start，退出后才 delete。
    std::vector<char> arguments;
    char *argv[kRuntimeArgc + 1] = {};
};

void Log(int priority, const std::string &message) {
    __android_log_write(priority, kLogTag, message.c_str());
}

void *RuntimeMain(void *opaque) {
    auto *start = static_cast<RuntimeStart *>(opaque);

    // 等价于 Qt 的 nodeThreadMain：用 strlen+1 游标把连续 NUL 分隔的块拆成 argv。
    char *cursor = start->arguments.data();
    for (int index = 0; index < kRuntimeArgc; ++index) {
        start->argv[index] = cursor;
        cursor += std::strlen(cursor) + 1;
    }

    Log(ANDROID_LOG_INFO, "node runtime thread started: " + start->script_path);
    int exit_code = 1;
    try {
        exit_code = node::Start(kRuntimeArgc, start->argv);
    } catch (const std::exception &error) {
        Log(ANDROID_LOG_ERROR, "node::Start threw an exception: " + std::string(error.what()));
        exit_code = -1;
    } catch (...) {
        Log(ANDROID_LOG_ERROR, "node::Start threw an unknown exception");
        exit_code = -1;
    }
    Log(exit_code == 0 ? ANDROID_LOG_INFO : ANDROID_LOG_ERROR,
        "node runtime exited with code " + std::to_string(exit_code) + ": " + start->script_path);

    if (g_java_vm != nullptr && g_node_host_class != nullptr && g_runtime_exited != nullptr) {
        JNIEnv *environment = nullptr;
        bool attached_here = false;
        if (g_java_vm->GetEnv(reinterpret_cast<void **>(&environment), JNI_VERSION_1_6) != JNI_OK) {
            attached_here = g_java_vm->AttachCurrentThread(&environment, nullptr) == JNI_OK;
        }
        if (environment != nullptr) {
            environment->CallStaticVoidMethod(g_node_host_class, g_runtime_exited,
                                              static_cast<jint>(exit_code));
            if (environment->ExceptionCheck()) {
                environment->ExceptionDescribe();
                environment->ExceptionClear();
            }
        }
        if (attached_here) {
            g_java_vm->DetachCurrentThread();
        }
    }

    g_runtime_running.store(false);
    delete start;
    return nullptr;
}

// Java 侧只传绝对路径与 ASCII 令牌。这里同时拒绝含内嵌 NUL 的字符串：
// GetStringUTFChars 返回的是 C 字符串，内嵌 NUL 会被 strlen 截断，
// 用 GetStringUTFLength 的长度对比可以避免把截断后的值交给 node::Start。
std::string ToString(JNIEnv *environment, jstring value) {
    if (value == nullptr) {
        return {};
    }
    const jsize expected_length = environment->GetStringUTFLength(value);
    const char *chars = environment->GetStringUTFChars(value, nullptr);
    if (chars == nullptr) {
        return {};
    }
    std::string result(chars);
    environment->ReleaseStringUTFChars(value, chars);
    if (result.size() != static_cast<std::size_t>(expected_length)) {
        return {};
    }
    return result;
}

// 缓存 NodeHost.onRuntimeExited 的全局类引用与静态方法 ID。
// 失败时释放本次申请的 global ref 并清掉 pending exception，之后仍可重试；
// 这样不会因为一次 JNI 查找失败就把 runtime 永久锁死。
bool EnsureExitCallback(JNIEnv *environment, jobject instance) {
    if (g_node_host_class != nullptr && g_runtime_exited != nullptr) {
        return true;
    }
    jclass local_class = environment->GetObjectClass(instance);
    if (local_class == nullptr) {
        if (environment->ExceptionCheck()) {
            environment->ExceptionClear();
        }
        return false;
    }
    jclass global_class = static_cast<jclass>(environment->NewGlobalRef(local_class));
    environment->DeleteLocalRef(local_class);
    if (global_class == nullptr) {
        if (environment->ExceptionCheck()) {
            environment->ExceptionClear();
        }
        return false;
    }
    jmethodID runtime_exited =
        environment->GetStaticMethodID(global_class, "onRuntimeExited", "(I)V");
    if (runtime_exited == nullptr) {
        if (environment->ExceptionCheck()) {
            environment->ExceptionClear();
        }
        environment->DeleteGlobalRef(global_class);
        return false;
    }
    if (g_node_host_class != nullptr) {
        environment->DeleteGlobalRef(g_node_host_class);
    }
    g_node_host_class = global_class;
    g_runtime_exited = runtime_exited;
    return true;
}

void AppendArgument(std::vector<char> *arguments, const std::string &value) {
    arguments->insert(arguments->end(), value.begin(), value.end());
    arguments->push_back('\0');
}

}  // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void * /*reserved*/) {
    g_java_vm = vm;
    return JNI_VERSION_1_6;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_rhine_music_database_node_NodeHost_nativeStart(JNIEnv *environment, jobject instance,
                                                    jstring script_path, jint port, jstring token) {
    if (environment == nullptr || instance == nullptr || script_path == nullptr || token == nullptr) {
        return JNI_FALSE;
    }
    if (port <= 0 || port > 65535) {
        Log(ANDROID_LOG_ERROR, "rejecting invalid loopback port");
        return JNI_FALSE;
    }

    RuntimeStart start;
    try {
        start.script_path = ToString(environment, script_path);
        start.port = std::to_string(static_cast<int>(port));
        start.token = ToString(environment, token);
    } catch (const std::exception &error) {
        Log(ANDROID_LOG_ERROR, "cannot read start arguments: " + std::string(error.what()));
        return JNI_FALSE;
    }
    if (start.script_path.empty() || start.token.empty()) {
        Log(ANDROID_LOG_ERROR, "rejecting empty script path or token");
        return JNI_FALSE;
    }
    // Kotlin 侧一律传 filesDir 下的绝对路径；相对路径在 node::Start 里会按进程 CWD 解析，
    // 而 app 进程的 CWD 是 "/"，放行相对路径等于接受一个不可预期的脚本位置。
    if (start.script_path.front() != '/') {
        Log(ANDROID_LOG_ERROR, "rejecting non-absolute runtime script: " + start.script_path);
        return JNI_FALSE;
    }
    if (access(start.script_path.c_str(), R_OK) != 0) {
        Log(ANDROID_LOG_ERROR, "runtime script is not readable: " + start.script_path);
        return JNI_FALSE;
    }
    struct stat script_stat {};
    if (stat(start.script_path.c_str(), &script_stat) != 0 || !S_ISREG(script_stat.st_mode)) {
        Log(ANDROID_LOG_ERROR, "runtime script is not a regular file: " + start.script_path);
        return JNI_FALSE;
    }
    if (g_runtime_claimed.exchange(true)) {
        Log(ANDROID_LOG_ERROR,
            "node runtime was already started; libnode cannot be restarted in-process");
        return JNI_FALSE;
    }

    if (!EnsureExitCallback(environment, instance)) {
        Log(ANDROID_LOG_ERROR, "cannot resolve NodeHost.onRuntimeExited callback");
        g_runtime_claimed.store(false);
        return JNI_FALSE;
    }

    RuntimeStart *heap_start = nullptr;
    try {
        AppendArgument(&start.arguments, "node");
        AppendArgument(&start.arguments, start.script_path);
        AppendArgument(&start.arguments, start.port);
        AppendArgument(&start.arguments, start.token);
        heap_start = new RuntimeStart(std::move(start));
    } catch (const std::exception &error) {
        Log(ANDROID_LOG_ERROR, "cannot allocate runtime arguments: " + std::string(error.what()));
        g_runtime_claimed.store(false);
        delete heap_start;
        return JNI_FALSE;
    } catch (...) {
        Log(ANDROID_LOG_ERROR, "cannot allocate runtime arguments");
        g_runtime_claimed.store(false);
        delete heap_start;
        return JNI_FALSE;
    }

    // 线程一旦启动就可能立刻结束并 delete heap_start，之后不能再解引用它。
    Log(ANDROID_LOG_INFO, "creating node runtime thread for loopback port " + heap_start->port);
    pthread_attr_t attributes;
    const int attribute_init = pthread_attr_init(&attributes);
    if (attribute_init != 0) {
        g_runtime_claimed.store(false);
        delete heap_start;
        Log(ANDROID_LOG_ERROR, "pthread_attr_init failed: " + std::to_string(attribute_init));
        return JNI_FALSE;
    }
    int attribute_result = pthread_attr_setstacksize(&attributes, kRuntimeStackBytes);
    if (attribute_result == 0) {
        attribute_result = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    }
    if (attribute_result != 0) {
        pthread_attr_destroy(&attributes);
        g_runtime_claimed.store(false);
        delete heap_start;
        Log(ANDROID_LOG_ERROR,
            "pthread attribute setup failed: " + std::to_string(attribute_result));
        return JNI_FALSE;
    }

    g_runtime_running.store(true);
    pthread_t thread;
    const int create_result = pthread_create(&thread, &attributes, RuntimeMain, heap_start);
    pthread_attr_destroy(&attributes);
    if (create_result != 0) {
        g_runtime_running.store(false);
        g_runtime_claimed.store(false);
        delete heap_start;
        Log(ANDROID_LOG_ERROR, "pthread_create failed: " + std::to_string(create_result));
        return JNI_FALSE;
    }
    Log(ANDROID_LOG_INFO, "node runtime thread created");
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_rhine_music_database_node_NodeHost_nativeIsRunning(JNIEnv * /*environment*/,
                                                         jobject /*instance*/) {
    return g_runtime_running.load() ? JNI_TRUE : JNI_FALSE;
}
