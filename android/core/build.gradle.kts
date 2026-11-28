plugins {
    id("org.jetbrains.kotlin.jvm")
}

dependencies {
    compileOnly("org.json:json:20240303")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

kotlin { jvmToolchain(17) }

tasks.test { useJUnit() }
