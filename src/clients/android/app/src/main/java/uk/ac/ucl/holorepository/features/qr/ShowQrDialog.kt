package uk.ac.ucl.holorepository.features.qr

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.ScanLink
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.QrDark
import uk.ac.ucl.holorepository.ui.theme.QrLight
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** What a QR code is for: a record on a server. */
data class QrTarget(val recordId: String, val title: String, val serverAddress: String)

/**
 * The doctor shows this to the patient (as iOS `ShowQRSheet`): a QR code for one record ([ScanLink]), including the
 * server address so the patient's phone knows where to download it from. Always light, so the code is dark on white
 * and cameras can read it, whatever the phone's setting.
 */
@Composable
fun ShowQrDialog(target: QrTarget, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        HoloRepositoryTheme(role = AppRole.Doctor, darkTheme = false) {
            ShowQrContent(target, onDismiss)
        }
    }
}

@Composable
private fun ShowQrContent(target: QrTarget, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val link = remember(target) { ScanLink.build(target.recordId, target.serverAddress) }
    val qr = remember(link) { qrBitmap(link) }
    HoloScreen(
        title = "Show QR to patient",
        modifier = Modifier.fillMaxSize(),
        actions = {
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = MinTouchTarget)) {
                Text("Done", fontWeight = FontWeight.SemiBold)
            }
        },
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(Spacing.m),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Spacing.m),
        ) {
            Text("Ask the patient to open HoloRepository, choose Patient, and scan this code.",
                 style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)

            Image(
                bitmap = qr.asImageBitmap(),
                contentDescription = "QR code for ${target.title}",
                filterQuality = FilterQuality.None,
                modifier = Modifier.widthIn(max = 320.dp).fillMaxWidth().aspectRatio(1f).background(QrLight),
            )

            Column(horizontalAlignment = Alignment.CenterHorizontally,
                   verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
                Text(target.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                     textAlign = TextAlign.Center)
                Text(target.serverAddress, style = MaterialTheme.typography.bodyMedium,
                     fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant,
                     textAlign = TextAlign.Center)
            }

            if (isLocalOnly(target.serverAddress)) {
                HoloCard {
                    Row(horizontalArrangement = Arrangement.spacedBy(Spacing.s)) {
                        Icon(Icons.Outlined.Warning, contentDescription = null, tint = HoloTheme.colors.pending,
                             modifier = Modifier.size(20.dp))
                        Text(
                            "The server address is ${target.serverAddress}, which only works on this device. Set the computer's network address in Settings so the patient's phone can reach it.",
                            style = MaterialTheme.typography.bodyMedium, color = HoloTheme.colors.pending,
                        )
                    }
                }
            }

            OutlinedButton(
                onClick = {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, link)
                    context.startActivity(Intent.createChooser(send, "Share link"))
                },
                modifier = Modifier.heightIn(min = MinTouchTarget),
            ) {
                Icon(Icons.Outlined.Share, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.size(Spacing.s))
                Text("Share link")
            }

            Text("Anyone with this code can open this scan: the server has no sign-in.",
                 style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                 textAlign = TextAlign.Center)
        }
    }
}

/**
 * 127.0.0.1 and localhost only mean "this device", and 10.0.2.2 only works from the Android emulator, so another
 * phone can't use them (iOS checks localhost, 127.0.0.1 and ::1).
 */
fun isLocalOnly(serverAddress: String): Boolean {
    val host = ServerAddress.parse(serverAddress)?.let { java.net.URI(it.text).host?.lowercase() } ?: return false
    return host in setOf("localhost", "127.0.0.1", "10.0.2.2", "::1", "[::1]")
}

/** The QR code (error correction M, as iOS), dark on white, one pixel per module plus a 2-module quiet zone. */
private fun qrBitmap(text: String): Bitmap {
    val matrix = QRCodeWriter().encode(
        text, BarcodeFormat.QR_CODE, 0, 0,
        mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 2),
    )
    val dark = QrDark.toArgb()
    val light = QrLight.toArgb()
    val pixels = IntArray(matrix.width * matrix.height) { i ->
        if (matrix.get(i % matrix.width, i / matrix.width)) dark else light
    }
    return Bitmap.createBitmap(pixels, matrix.width, matrix.height, Bitmap.Config.ARGB_8888)
}

@PreviewLightDark
@Composable
private fun ShowQrPreview() {
    HoloRepositoryTheme(role = AppRole.Doctor, darkTheme = false) {
        ShowQrContent(QrTarget("c8a2e42b515041e8a6668fb258a319cc", "Scan c8a2e42b", "http://10.0.2.2:8000"), onDismiss = {})
    }
}
