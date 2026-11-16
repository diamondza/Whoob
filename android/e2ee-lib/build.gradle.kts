plugins {
  kotlin("jvm")
}

dependencies {
  compileOnly("org.json:json:20240303")   // Android bundles org.json; this provides it for JVM unit tests
  // Argon2id (v2 wrap KDF). lazysodium-java bundles the native libsodium for JVM tests; in the real ANDROID app use
  // `com.goterl:lazysodium-android:5.1.0@aar` (ships the .so per ABI) + the same jna.
  implementation("com.goterl:lazysodium-java:5.1.4")
  implementation("net.java.dev.jna:jna:5.13.0")
  testImplementation("org.json:json:20240303")
  testImplementation("junit:junit:4.13.2")
}

kotlin { jvmToolchain(17) }

tasks.test { useJUnit() }
