allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

subprojects {
    if (name == "flutter_inappwebview_android") {
        val buildScript = file("build.gradle")
        if (buildScript.exists()) {
            val text = buildScript.readText()
            if (text.contains("proguard-android.txt")) {
                buildScript.writeText(
                    text.replace("proguard-android.txt", "proguard-android-optimize.txt"),
                )
                logger.lifecycle(
                    "catnap: 已修正 flutter_inappwebview_android 的 ProGuard 别名" +
                        "（AGP 9 兼容，见 android/build.gradle.kts 的兼容层 B）",
                )
            }
        }
    }
}

// 临时兼容层：给「AGP 8+ 之前发布的老插件」补 namespace + 抬高 compileSdk。现象一（配置阶段就失败）：A problem occurred configuring project ':isar_flutter_libs'. > Namespace not specified. Specify a namespace in the module's build file 现象二：Execution failed for task ':isar_flutter_libs:checkDebugAarMetadata'. Dependency 'androidx.core:core-ktx:1.13.1' requires ... compile against version 33 or later ... :isar_flutter_libs is currently compiled against android-30. 原因：AGP 8 起每个 Android 模块（含插件自带的 android 模块）必须声明 namespace；而 isar_flutter_libs 3.1.0+1 的 build.gradle 里写死了 `compileSdkVersion 30`，新版 androidx 依赖要求 33+。这里在配置收尾时用 反射统一补上，反射是为了不绑定 AGP 的具体类型（AGP 9 已移除旧的 BaseExtension）。等 isar 发布支持 AGP 8+ 的版本后，整块可以删掉。必须放在下面 `evaluationDependsOn(":app")` 之前：那一句会强制求值所有 子工程，之后再注册 afterEvaluate 会直接报 "Cannot run Project.afterEvaluate(Action) when the project is already evaluated"。
subprojects {
    afterEvaluate {
        val androidExt = extensions.findByName("android") ?: return@afterEvaluate
        try {
            // ① 补 namespace
            val getNamespace = androidExt.javaClass.methods.firstOrNull {
                it.name == "getNamespace" && it.parameterCount == 0
            }
            if (getNamespace != null && getNamespace.invoke(androidExt) == null) {
                val setNamespace = androidExt.javaClass.methods.firstOrNull {
                    it.name == "setNamespace" && it.parameterCount == 1
                }
                if (setNamespace != null) {
                    val fallback = "dev.isar." +
                        project.name.replace('-', '_').replace('+', '_')
                    setNamespace.invoke(androidExt, fallback)
                }
            }

            // ② 抬高 compileSdk 到 36（与 flutter.compileSdkVersion 对齐）。
            val getCompileSdk = androidExt.javaClass.methods.firstOrNull {
                it.name == "getCompileSdk" && it.parameterCount == 0
            }
            val current = getCompileSdk?.invoke(androidExt) as? Int
            if (current == null || current < 36) {
                val setCompileSdk = androidExt.javaClass.methods.firstOrNull {
                    it.name == "setCompileSdk" && it.parameterCount == 1
                }
                if (setCompileSdk != null) {
                    setCompileSdk.invoke(androidExt, 36)
                } else {
                    androidExt.javaClass.methods.firstOrNull {
                        it.name == "setCompileSdkVersion" && it.parameterCount == 1
                    }?.invoke(androidExt, "android-36")
                }
            }
        } catch (_: Exception) {
            // 补不上就交给 AGP 自己报错，不要掩盖真实问题
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
