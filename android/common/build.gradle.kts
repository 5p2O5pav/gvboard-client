import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.util.Properties

plugins {
    id("com.android.library")
}

val brandingProperties = Properties().apply {
    val brandingFile = rootProject.projectDir.parentFile.resolve("build/branding/android.properties")
    if (brandingFile.exists()) {
        brandingFile.inputStream().use { load(it) }
    }
}
val clientName = brandingProperties.getProperty("client.name")
    ?: System.getenv("CLIENT_NAME")
    ?: "GVBoard"
val debugAppName = brandingProperties.getProperty("client.debug.name") ?: "$clientName Debug"

android {
    namespace = "com.follow.gvboard.common"
    compileSdk = libs.versions.compileSdk.get().toInt()

    defaultConfig {
        minSdk = libs.versions.minSdk.get().toInt()
        resValue("string", "app_name", clientName)
        resValue("string", "debug_app_name", debugAppName)
        resValue("string", "service_channel_name", "$clientName Service")
    }

    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        // Unit tests live under android/tests/ instead of each module's src/test.
        getByName("test").java.setSrcDirs(listOf("../tests/common"))
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(libs.androidx.core)
    implementation(libs.gson)
    testImplementation(libs.junit)
}
