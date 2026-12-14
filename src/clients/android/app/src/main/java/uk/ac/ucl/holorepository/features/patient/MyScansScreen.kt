package uk.ac.ucl.holorepository.features.patient

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.OpenedScan
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.components.PreviewSurface
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** The patient's scans: only the ones opened by QR code or link on this phone, newest first (as iOS `MyScansView`). */
@Composable
fun MyScansScreen(
    onOpen: (OpenedScan) -> Unit,
    onScanQr: () -> Unit,
    viewModel: MyScansViewModel = viewModel(factory = MyScansViewModel.Factory),
) {
    val scans by viewModel.scans.collectAsStateWithLifecycle()
    MyScansContent(scans, onOpen = onOpen, onRemove = viewModel::remove, onScanQr = onScanQr)
}

@Composable
private fun MyScansContent(
    scans: List<OpenedScan>?,
    onOpen: (OpenedScan) -> Unit,
    onRemove: (OpenedScan) -> Unit,
    onScanQr: () -> Unit,
) {
    HoloScreen(title = "My scans") { padding ->
        val modifier = Modifier.fillMaxSize().padding(padding)
        when {
            scans == null -> Box(modifier)
            scans.isEmpty() -> MessageState(
                icon = Icons.Outlined.ViewInAr,
                title = "No scans yet",
                message = "When your doctor shows you a QR code for your scan, scan it here. Your scan is then saved on this phone.",
                modifier = modifier,
                actionLabel = "Scan a QR code", onAction = onScanQr,
            )
            else -> LazyColumn(modifier, contentPadding = PaddingValues(Spacing.m),
                               verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
                item {
                    val shape = RoundedCornerShape(Radius.card)
                    Column(
                        Modifier.clip(shape).background(HoloTheme.colors.card, shape)
                            .border(1.dp, HoloTheme.colors.cardBorder, shape)
                    ) {
                        scans.forEachIndexed { index, scan ->
                            if (index > 0) HorizontalDivider(color = HoloTheme.colors.cardBorder)
                            ScanRow(scan, onOpen = { onOpen(scan) }, onRemove = { onRemove(scan) })
                        }
                    }
                }
                item {
                    Text(
                        "Saved on this phone only. Use the menu on a scan to remove it.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = Spacing.m),
                    )
                }
            }
        }
    }
}

/** One scan, in plain words. */
@Composable
private fun ScanRow(scan: OpenedScan, onOpen: () -> Unit, onRemove: () -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    val added = "Added ${formatDate(scan.openedAt)}"
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClickLabel = "Open your scan", onClick = onOpen)
            .semantics { customActions = listOf(CustomAccessibilityAction("Remove") { onRemove(); true }) }
            .padding(start = Spacing.m, top = Spacing.s, bottom = Spacing.s)
            .heightIn(min = MinTouchTarget),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
            Text(scan.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(added, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                scan.serverAddress, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
            )
        }
        Box {
            IconButton(onClick = { menuOpen = true }) {
                Icon(Icons.Outlined.MoreVert, contentDescription = "More options for ${scan.title}")
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                DropdownMenuItem(
                    text = { Text("Remove from this phone") },
                    leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null) },
                    onClick = { menuOpen = false; onRemove() },
                )
            }
        }
    }
}

private val dateFormat: DateTimeFormatter =
    DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).withZone(ZoneId.systemDefault())

/** e.g. "8 December 2026", in the phone's language (as iOS `.dateTime.day().month(.wide).year()`). */
private fun formatDate(millis: Long): String = dateFormat.format(Instant.ofEpochMilli(millis))

@PreviewLightDark
@Composable
private fun MyScansEmptyPreview() {
    PreviewSurface(AppRole.Patient) { MyScansContent(emptyList(), onOpen = {}, onRemove = {}, onScanQr = {}) }
}
