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
        if (libnodeFile.exists()) {
            externalNativeBuild {
                cmake {
                    arguments += listOf("-DANDROID_STL=c++_shared")
                }
            }
        }
    }

    if (libnodeFile.exists()) {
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

// release 包必须同时具备 libnode.so 与首启资源清单；debug 允许先跑纯 Dart UI。
val verifyM0NativeInputs = tasks.register("verifyM0NativeInputs") {
    group = "verification"
    description = "M0 gate: release 构建前确认 libnode.so 与 assets/node 资源已就位。"
    doLast {
        val missing = buildList {
            if (!libnodeFile.exists()) {
                add("${libnodeFile.path}（运行 node scripts/prepare-flutter-android-bundle.cjs）")
            }
            if (!nodeBundleManifestFile.exists()) {
                add("${nodeBundleManifestFile.path}（运行 node scripts/prepare-flutter-android-bundle.cjs）")
            }
        }
        if (missing.isNotEmpty()) {
            throw GradleException(
                "M0 release 构建缺少原生输入：\n" + missing.joinToString("\n"),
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
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
