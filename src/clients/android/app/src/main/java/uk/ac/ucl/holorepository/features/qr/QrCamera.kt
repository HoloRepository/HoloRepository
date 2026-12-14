package uk.ac.ucl.holorepository.features.qr

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.mlkit.vision.MlKitAnalyzer
import androidx.camera.view.CameraController
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.NoPhotography
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** Whether the camera can be used for scanning (as iOS `CameraState`). */
private enum class CameraAccess { Ready, Asking, Denied, NoCamera }

/**
 * The camera part of Scan QR (as iOS `QRScannerView`): asks for camera access the first time, then reads QR codes
 * and reports each one's text. If access is refused it says so and offers the app's page in Settings, and looks
 * again when the app comes back to the front. With no camera, only pasting is offered.
 */
@Composable
fun QrCameraSection(onCode: (String) -> Unit) {
    val context = LocalContext.current
    var asked by rememberSaveable { mutableStateOf(false) }
    var access by remember { mutableStateOf(cameraAccess(context, asked)) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        asked = true
        access = cameraAccess(context, asked = true)
    }
    // Coming back from Settings, camera access may have been turned on (or off).
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { access = cameraAccess(context, asked) }
    LaunchedEffect(access) {
        if (access == CameraAccess.Asking && !asked) launcher.launch(Manifest.permission.CAMERA)
    }

    when (access) {
        CameraAccess.Ready -> QrCamera(onCode)
        CameraAccess.Asking -> Column(
            Modifier.fillMaxWidth().heightIn(min = 200.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Spacing.s, Alignment.CenterVertically),
        ) {
            CircularProgressIndicator()
            Text("Asking to use the camera…", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        CameraAccess.Denied -> CameraNote(
            Icons.Outlined.PhotoCamera, "Camera access is off",
            "To scan QR codes, turn on Camera for HoloRepository in Settings. Or paste the link below.",
        ) {
            OutlinedButton(
                onClick = {
                    context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                                 Uri.fromParts("package", context.packageName, null)))
                },
                modifier = Modifier.heightIn(min = MinTouchTarget).semantics {
                    contentDescription = "Open Settings, to turn on the camera for HoloRepository"
                },
            ) { Text("Open Settings") }
        }
        CameraAccess.NoCamera -> CameraNote(
            Icons.Outlined.NoPhotography, "No camera",
            "This device has no camera. Paste the link below instead.",
        )
    }
}

private fun cameraAccess(context: Context, asked: Boolean): CameraAccess = when {
    !context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) -> CameraAccess.NoCamera
    ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED ->
        CameraAccess.Ready
    asked -> CameraAccess.Denied
    else -> CameraAccess.Asking
}

@Composable
private fun CameraNote(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    message: String,
    action: (@Composable () -> Unit)? = null,
) {
    HoloCard {
        Column(
            Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(32.dp),
                 tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(message, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center,
                 color = MaterialTheme.colorScheme.onSurfaceVariant)
            action?.invoke()
        }
    }
}

/**
 * The camera feed, reporting each QR code it reads. A code kept in view is reported once; after it has been out of
 * view for 3 s it is reported again (e.g. after the server couldn't be reached), as iOS. The camera is bound to this
 * screen's lifecycle and released when it leaves the screen (another tab, or the app in the background).
 */
@Composable
private fun QrCamera(onCode: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val haptics = LocalHapticFeedback.current
    val currentOnCode by rememberUpdatedState(onCode)
    val controller = remember { LifecycleCameraController(context) }

    DisposableEffect(lifecycleOwner) {
        val scanner = BarcodeScanning.getClient(
            BarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
        )
        val executor = ContextCompat.getMainExecutor(context)
        var lastCode: String? = null
        var lastSeen = 0L
        controller.setImageAnalysisAnalyzer(
            executor,
            MlKitAnalyzer(listOf(scanner), ImageAnalysis.COORDINATE_SYSTEM_ORIGINAL, executor) { result ->
                val code = result.getValue(scanner)?.firstNotNullOfOrNull { it.rawValue } ?: return@MlKitAnalyzer
                val now = SystemClock.elapsedRealtime()
                val isRepeat = code == lastCode && now - lastSeen < 3_000
                lastCode = code
                lastSeen = now
                if (!isRepeat) {
                    haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                    currentOnCode(code)
                }
            },
        )
        val pm = context.packageManager
        controller.cameraSelector =
            if (!pm.hasSystemFeature(PackageManager.FEATURE_CAMERA) && pm.hasSystemFeature(PackageManager.FEATURE_CAMERA_FRONT))
                CameraSelector.DEFAULT_FRONT_CAMERA
            else CameraSelector.DEFAULT_BACK_CAMERA
        controller.setEnabledUseCases(CameraController.IMAGE_ANALYSIS)
        controller.bindToLifecycle(lifecycleOwner)
        onDispose {
            controller.unbind()
            controller.clearImageAnalysisAnalyzer()
            scanner.close()
        }
    }

    val shape = RoundedCornerShape(Radius.card)
    Box(
        Modifier.fillMaxWidth().aspectRatio(1f).clip(shape)
            .semantics(mergeDescendants = true) { contentDescription = "Camera. Point it at the QR code." },
        contentAlignment = Alignment.BottomCenter,
    ) {
        AndroidView(
            factory = { PreviewView(it).apply {
                scaleType = PreviewView.ScaleType.FILL_CENTER
                this.controller = controller
            } },
            modifier = Modifier.fillMaxSize(),
        )
        Text(
            "Point the camera at the QR code",
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(Spacing.m)
                .background(MaterialTheme.colorScheme.surface.copy(alpha = 0.85f), RoundedCornerShape(50))
                .padding(horizontal = Spacing.m, vertical = Spacing.s),
        )
    }
}
