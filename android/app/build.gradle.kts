import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 发布签名：优先从环境变量（ANDROID_KEYSTORE_FILE / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD）读取；
// 其后依次尝试 android/keystore.properties 与 ~/Downloads/keystore.properties。后者只接受本项目配套密钥，
// 相对 storeFile 按 properties 所在目录解析，因此密钥与明文密码都无需复制进工作区。
// 本 App 唯一会联系的项目服务器（心跳、托管、协助刷新、更新检查）。默认官网；
// 给 beta 站测试的预发布包：./gradlew assembleRelease -PkebiaoSite=https://beta.kebiao.nufe.wiki
val kebiaoSite = (findProperty("kebiaoSite") as String?)?.trimEnd('/') ?: "https://kebiao.nufe.wiki"
require(Regex("""^https://[a-z0-9.-]+$""").matches(kebiaoSite)) { "kebiaoSite 必须是 https://主机名" }

val localKeystoreProperties = rootProject.file("keystore.properties").takeIf { it.isFile }
val downloadsKeystoreProperties = File(System.getProperty("user.home"), "Downloads/keystore.properties").takeIf { file ->
    file.isFile && runCatching {
        val properties = Properties().apply { file.inputStream().use { load(it) } }
        File(properties.getProperty("storeFile", "")).name == "nufe-kebiao-release.jks"
    }.getOrDefault(false)
}
val keystore = (localKeystoreProperties ?: downloadsKeystoreProperties)?.let { file ->
    file to Properties().apply { file.inputStream().use { load(it) } }
}
val envKeystoreFile = System.getenv("ANDROID_KEYSTORE_FILE")?.takeIf { it.isNotBlank() }
val envKeystorePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
val envKeyAlias = System.getenv("ANDROID_KEY_ALIAS")
val envKeyPassword = System.getenv("ANDROID_KEY_PASSWORD")

android {
    namespace = "wiki.nufe.kebiao"
    compileSdk = 37

    defaultConfig {
        applicationId = "wiki.nufe.kebiao"
        minSdk = 26
        targetSdk = 37
        versionCode = 43
        versionName = "2.6.2"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("String", "SITE", "\"$kebiaoSite\"")
    }

    signingConfigs {
        if (envKeystoreFile != null && envKeystorePassword != null && envKeyAlias != null && envKeyPassword != null) {
            create("release") {
                storeFile = file(envKeystoreFile)
                storePassword = envKeystorePassword
                keyAlias = envKeyAlias
                keyPassword = envKeyPassword
            }
        } else if (keystore != null) {
            create("release") {
                val (propertiesFile, properties) = keystore
                val configuredFile = File(properties.getProperty("storeFile"))
                storeFile = if (configuredFile.isAbsolute) configuredFile else File(propertiesFile.parentFile, configuredFile.path)
                storePassword = properties.getProperty("storePassword")
                keyAlias = properties.getProperty("keyAlias")
                keyPassword = properties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }

    sourceSets {
        getByName("androidTest").assets.directories.add("src/test/resources")
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    androidResources {
        localeFilters += listOf("zh", "zh-rCN")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2026.09.00")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.glance:glance-appwidget:1.2.0")
    implementation("androidx.glance:glance-material3:1.2.0")
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    if (file("libs/zju-connect.aar").exists()) implementation(files("libs/zju-connect.aar"))
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    androidTestImplementation(composeBom)
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.7.0")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}
