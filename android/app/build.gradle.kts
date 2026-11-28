plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val whoopBrokerUrl = providers.gradleProperty("whoopBrokerUrl").orNull?.trimEnd('/') ?: ""
require(whoopBrokerUrl.isEmpty() || whoopBrokerUrl.matches(Regex("https://[A-Za-z0-9.-]+(?::[0-9]+)?"))) {
    "whoopBrokerUrl must be an HTTPS origin."
}

android {
    namespace = "com.tata.whoop"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.tata.whoop"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.0.1"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }

    buildTypes {
        debug {
            val broker = whoopBrokerUrl.ifEmpty { "http://127.0.0.1:8791" }
            buildConfigField("String", "WHOOP_BROKER_URL", "\"$broker\"")
        }
        release {
            isMinifyEnabled = false
            buildConfigField("String", "WHOOP_BROKER_URL", "\"$whoopBrokerUrl\"")
        }
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.credentials:credentials:1.3.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.3.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.1.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    debugImplementation("androidx.compose.ui:ui-tooling")

    implementation(project(":core"))
    implementation(project(":e2ee-lib")) {
        exclude(group = "com.goterl", module = "lazysodium-java")
        exclude(group = "net.java.dev.jna", module = "jna")
    }
    implementation("com.goterl:lazysodium-android:5.1.0@aar")
    implementation("net.java.dev.jna:jna:5.13.0@aar")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.8.1")
    testImplementation("org.json:json:20240303")
    testImplementation("com.goterl:lazysodium-java:5.1.4")
    testImplementation("net.java.dev.jna:jna:5.13.0")
}
