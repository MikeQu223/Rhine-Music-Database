import groovy.json.JsonSlurper
import java.io.File
import java.security.MessageDigest
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // gradle.properties 关闭了 AGP 内置 Kotlin（android.builtInKotlin=false），
    // MainActivity/NodeHost 与 JVM 单测都需要显式应用 KGP（本文件末尾的 kotlin{} 也依赖它）。
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// M0 §3.7：libnode.so 不随仓库提交，由 scripts/prepare-flutter-android-bundle.cjs 从
// nodejs-mobile v18.20.4 下载并按 vendor/nodejs-mobile/android-source.json 校验后放入这里。
// CMake 只把它声明为 IMPORTED 目标并链接，绝不重复构建 Node。
val libnodeFile = file("src/main/jniLibs/arm64-v8a/libnode.so")
val nodeBundleManifestFile = file("src/main/assets/node/bundle.json")
// externalNativeBuild 只在配置阶段看到 libnode.so 时注册。release gate 必须记住这个事实：
// 否则“配置时没有、构建前才补上”的 libnode 会让 gate 误以为 nodehost 也会被构建。
val cmakeConfigured = libnodeFile.exists()

fun sha256Hex(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().buffered().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = input.read(buffer)
            if (read < 0) {
                break
            }
            digest.update(buffer, 0, read)
        }
    }
    return digest.digest().joinToString("") { byte ->
        (byte.toInt() and 0xFF).toString(16).padStart(2, '0')
    }
}

// 校验 bundle.json 的格式、版本戳，以及每个条目的大小与 SHA-256。
// 这样 release gate 不只是“文件存在”，而是确认首启解压的输入确实完整且未被替换。
fun verifyNodeBundleManifest(assetsRoot: File, manifestFile: File, problems: MutableList<String>) {
    val root = try {
        JsonSlurper().parse(manifestFile) as? Map<*, *>
    } catch (error: Exception) {
        problems.add("${manifestFile.path} 解析失败: ${error.message}")
        return
    }
    if (root == null) {
        problems.add("${manifestFile.path} 不是 JSON 对象")
        return
    }
    if ((root["format"] as? Number)?.toInt() != 1) {
        problems.add("${manifestFile.path} 的 format 必须为 1")
    }
    if ((root["bundleVersion"] as? String).isNullOrBlank()) {
        problems.add("${manifestFile.path} 缺少 bundleVersion")
    }
    val files = root["files"] as? List<*>
    if (files == null || files.isEmpty()) {
        problems.add("${manifestFile.path} 的 files 为空")
        return
    }

    val canonicalRoot = assetsRoot.canonicalFile.toPath()
    val listedPaths = HashSet<String>()
    files.forEachIndexed { index, rawEntry ->
        val entry = rawEntry as? Map<*, *>
        if (entry == null) {
            problems.add("${manifestFile.path} files[$index] 不是对象")
            return@forEachIndexed
        }
        val path = entry["path"] as? String
        val expectedSize = (entry["bytes"] as? Number)?.toLong()
        val expectedSha = (entry["sha256"] as? String)?.lowercase()
        if (path.isNullOrBlank() || expectedSize == null || expectedSha == null) {
            problems.add("${manifestFile.path} files[$index] 缺少 path/bytes/sha256")
            return@forEachIndexed
        }
        if (!Regex("[0-9a-f]{64}").matches(expectedSha)) {
            problems.add("${manifestFile.path} files[$index] 的 sha256 不是 64 位小写十六进制")
            return@forEachIndexed
        }
        // 与 NodeBundle.safeRelativePath 保持一致：拒绝反斜杠与 NUL，而不是把两者“修好”，
        // 否则 gate 可能放行一份运行时会拒绝的清单。
        if (path.contains('\\') || path.contains('\u0000')) {
            problems.add("${manifestFile.path} 的资源路径含反斜杠或 NUL: $path")
            return@forEachIndexed
        }
        val normalized = path
        val segments = normalized.split('/')
        if (normalized.startsWith("/") || segments.any { it.isEmpty() || it == "." || it == ".." }) {
            problems.add("${manifestFile.path} 含不安全路径: $path")
            return@forEachIndexed
        }
        if (
            normalized == "bundle.json" ||
            normalized == ".bundle-stamp.json" ||
            normalized.startsWith(".bundle-stamp.json.")
        ) {
            problems.add("${manifestFile.path} 不能声明保留文件: $path")
            return@forEachIndexed
        }
        if (!listedPaths.add(normalized)) {
            problems.add("${manifestFile.path} 含重复条目: $path")
            return@forEachIndexed
        }
        val file = File(assetsRoot, normalized)
        val canonicalFile = try {
            file.canonicalFile
        } catch (error: Exception) {
            problems.add("${manifestFile.path} 无法解析路径 $path: ${error.message}")
            return@forEachIndexed
        }
        if (!canonicalFile.toPath().startsWith(canonicalRoot)) {
            problems.add("${manifestFile.path} 的路径越出 assets/node: $path")
            return@forEachIndexed
        }
        if (!canonicalFile.isFile) {
            problems.add("${manifestFile.path} 列出的文件不存在: $path")
            return@forEachIndexed
        }
        if (canonicalFile.length() != expectedSize) {
            problems.add("${manifestFile.path} 文件大小不符: $path")
            return@forEachIndexed
        }
        val actualSha = try {
            sha256Hex(canonicalFile)
        } catch (error: Exception) {
            problems.add("${manifestFile.path} 无法读取 $path: ${error.message}")
            return@forEachIndexed
        }
        if (actualSha != expectedSha) {
            problems.add("${manifestFile.path} 文件 SHA-256 不符: $path")
            return@forEachIndexed
        }
    }
    listOf("MusicBridge/ios-runtime.cjs", "MusicBridge/worker.cjs").forEach { required ->
        if (!listedPaths.contains(required)) {
            problems.add("${manifestFile.path} 缺少必需条目: $required")
        }
    }
}

android {
    namespace = "rhine.music.database"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "rhine.music.database"
        // 计划 §3.7 明确固定 24，不使用 flutter.minSdkVersion（后者会随 Flutter 升级漂移）。
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // M0 只承诺 arm64-v8a 冷启动与原生库门禁；其它 ABI 没有 libnode.so。
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
        if (cmakeConfigured) {
            externalNativeBuild {
                cmake {
                    arguments += listOf("-DANDROID_STL=c++_shared")
                }
            }
        }
    }

    if (cmakeConfigured) {
        externalNativeBuild {
            cmake {
                path = file("src/main/cpp/CMakeLists.txt")
            }
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

if (!libnodeFile.exists()) {
    logger.warn(
        "[M0] 未找到 ${libnodeFile.path}：跳过 nodehost 原生构建。" +
            " 运行 node scripts/prepare-flutter-android-bundle.cjs 后重新 sync Gradle。",
    )
}

// 16 KB 页对齐是 libnode.so 自身的 ELF 属性，SHA/大小校验不能替代它。
// 直接复用仓库脚本，release gate 在 preReleaseBuild 前硬失败，避免 4 KB 预编译混入。
val checkLibnode16Kb = tasks.register<Exec>("checkLibnode16Kb") {
    group = "verification"
    description = "M0 gate: 校验 libnode.so 每个 LOAD 段按 16 KB 页对齐。"
    val script = rootProject.projectDir.parentFile.resolve("scripts/check-libnode-16kb.sh")
    commandLine("bash", script.absolutePath, libnodeFile.absolutePath)
}

// release 包必须同时具备 libnode.so 与首启资源清单；debug 允许先跑纯 Dart UI。
// gate 只做静态输入校验，不替代 unzip -l APK / llvm-readelf -d libnode.so 的产物检查。
val verifyM0NativeInputs = tasks.register("verifyM0NativeInputs") {
    group = "verification"
    description = "M0 gate: release 构建前校验 libnode.so、bundle.json 与 assets/node 内容。"
    dependsOn(checkLibnode16Kb)
    doLast {
        val problems = mutableListOf<String>()
        if (!cmakeConfigured) {
            problems.add(
                "配置阶段未注册 externalNativeBuild（libnode.so 当时不存在）；" +
                    "准备资源后必须重新 sync Gradle，否则 release 包不会有 nodehost",
            )
        }
        if (!libnodeFile.isFile) {
            problems.add("${libnodeFile.path}（运行 node scripts/prepare-flutter-android-bundle.cjs）")
        } else {
            // rootProject 是 android/，vendor 在仓库根目录（android 的上一级）。
            val sourceFile = rootProject.projectDir.parentFile
                .resolve("vendor/nodejs-mobile/android-source.json")
            if (!sourceFile.isFile) {
                problems.add("缺少 ${sourceFile.path}，无法核对 libnode.so 的 SHA-256")
            } else {
                val source = try {
                    JsonSlurper().parse(sourceFile) as? Map<*, *>
                } catch (error: Exception) {
                    problems.add("${sourceFile.path} 解析失败: ${error.message}")
                    null
                }
                // 本轨道可从受支持源码构建 16 KB libnode；构建 provenance 与产物一起进入
                // gate 校验，而不是为“本地产物”放宽 SHA/大小检查。
                val buildProvenanceFile = rootProject.projectDir.parentFile
                    .resolve("vendor/nodejs-mobile/libnode-arm64-build.json")
                val buildProvenance = if (buildProvenanceFile.isFile) {
                    try {
                        JsonSlurper().parse(buildProvenanceFile) as? Map<*, *>
                    } catch (error: Exception) {
                        problems.add("${buildProvenanceFile.path} 解析失败: ${error.message}")
                        null
                    }
                } else {
                    null
                }
                if (buildProvenance != null && (buildProvenance["abi"] as? String) != "arm64-v8a") {
                    problems.add("${buildProvenanceFile.path} 的 abi 不是 arm64-v8a")
                }
                val expectedSha = (
                    (buildProvenance?.get("libnodeSha256") as? String)
                        ?: (source?.get("libnodeSha256") as? String)
                )?.lowercase()
                val expectedBytes =
                    (buildProvenance?.get("libnodeBytes") as? Number)?.toLong()
                        ?: (source?.get("libnodeBytes") as? Number)?.toLong()
                if (expectedSha.isNullOrBlank() || !Regex("[0-9a-f]{64}").matches(expectedSha)) {
                    problems.add("${sourceFile.path} 缺少合法的 libnodeSha256（不是压缩包的 sha256）")
                }
                if (expectedBytes == null || expectedBytes <= 0) {
                    problems.add("${sourceFile.path} 缺少合法的 libnodeBytes")
                } else if (libnodeFile.length() != expectedBytes) {
                    problems.add(
                        "${libnodeFile.path} 大小不符：实际 ${libnodeFile.length()}，期望 $expectedBytes",
                    )
                }
                if (!expectedSha.isNullOrBlank()) {
                    val actualSha = try {
                        sha256Hex(libnodeFile)
                    } catch (error: Exception) {
                        problems.add("无法读取 ${libnodeFile.path}: ${error.message}")
                        null
                    }
                    if (actualSha != null && actualSha != expectedSha) {
                        problems.add(
                            "${libnodeFile.path} 的 SHA-256 与 android-source.json 不符：" +
                                "实际 $actualSha，期望 $expectedSha",
                        )
                    }
                }
            }
        }
        if (!nodeBundleManifestFile.isFile) {
            problems.add("${nodeBundleManifestFile.path}（运行 node scripts/prepare-flutter-android-bundle.cjs）")
        } else {
            verifyNodeBundleManifest(file("src/main/assets/node"), nodeBundleManifestFile, problems)
        }
        if (problems.isNotEmpty()) {
            throw GradleException(
                "M0 release 构建的原生输入校验失败（${problems.size} 项）：\n" +
                    problems.joinToString("\n"),
            )
        }
    }
}

tasks.configureEach {
    if (name == "preReleaseBuild" || name == "assembleRelease" || name == "bundleRelease") {
        dependsOn(verifyM0NativeInputs)
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // WindowCompat 由 MainActivity 直接使用；显式声明，避免依赖 Flutter embedding 的传递版本。
    implementation("androidx.core:core-ktx:1.13.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
