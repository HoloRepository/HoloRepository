import javax.inject.Inject

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "uk.ac.ucl.holorepository"
    // Compiled against the newest installed SDK; targets 35 as the project rules ask.
    compileSdk {
        version = release(37)
    }

    defaultConfig {
        // The same id as the iOS app's bundle id.
        applicationId = "uk.ac.ucl.holorepository"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            optimization {
                enable = true
                packageScope = setOf("androidx.**", "kotlin.**", "kotlinx.**")
            }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
}

// The viewer page (NiiVue) and the server's label names have one copy, in the iOS app. They are copied into each
// variant's generated assets at build time (assets/viewer/ and assets/server_labels.json), so nothing is committed
// twice. Change them in the iOS folder only.
abstract class CopyViewerAssets : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val viewerDir: DirectoryProperty

    // Optional: the iOS app no longer has it (every server result has its own label table).
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.NAME_ONLY)
    abstract val serverLabels: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:Inject
    abstract val files: FileSystemOperations

    @TaskAction
    fun copy() {
        files.sync {
            from(viewerDir)
            into(outputDir.dir("viewer"))
        }
        files.copy {
            from(serverLabels)
            into(outputDir)
        }
    }
}

val iosResources = rootProject.layout.projectDirectory.dir("../ios/HoloRepository/Resources")

androidComponents {
    onVariants { variant ->
        val copyViewer = tasks.register<CopyViewerAssets>("copy${variant.name.replaceFirstChar { it.uppercase() }}ViewerAssets") {
            viewerDir.set(iosResources.dir("Viewer"))
            serverLabels.from(iosResources.file("Server/server_labels.json").asFile.takeIf { it.exists() })
        }
        variant.sources.assets?.addGeneratedSourceDirectory(copyViewer, CopyViewerAssets::outputDir)
    }
}

dependencies {
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.datastore.preferences)
    implementation(libs.retrofit)
    implementation(libs.retrofit.converter.kotlinx.serialization)
    implementation(libs.okhttp)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.androidx.camera.mlkit.vision)
    implementation(libs.mlkit.barcode.scanning)
    implementation(libs.zxing.core)
    implementation(libs.androidx.webkit)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)

    debugImplementation(libs.androidx.compose.ui.tooling)
}
