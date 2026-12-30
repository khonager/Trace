
repositories {
    maven {
        url = uri("https://raw.githubusercontent.com/rustls/rustls-platform-verifier/maven-archive/android-release-support/maven/")
        content { includeModule("org.rustls", "rustls-platform-verifier") }
    }
}
dependencies {
    add("debugImplementation", "org.rustls:rustls-platform-verifier:0.2.0")
}
android {
    buildTypes.getByName("debug") { applicationIdSuffix = ".rustprobe" }
}
