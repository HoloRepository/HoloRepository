package uk.ac.ucl.holorepository.features.viewer

import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.QrCode
import androidx.compose.material.icons.outlined.Restore
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.data.ServerScanLoader.Stage
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge
import uk.ac.ucl.holorepository.core.viewer.ViewerWebView
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel.Phase
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * A server scan in the web viewer, always dark. Doctor (iOS `ServerScanViewerView`): the organs in 3D with a
 * subtitle, tap to name, Show QR to patient. Patient (iOS `GuidedViewerView` as it opens): the main organs in 3D, tap
 * to name, no clinician tools. Loading, failure (Try again) and server-unreachable states cover the page.
 */
@Composable
fun ServerScanViewerScreen(
    target: ViewerTarget,
    /** Changes for each opening, so a new opening of the same scan starts afresh. */
    token: Long,
    onBack: () -> Unit,
    /** Doctor only: shows the QR code for this scan. */
    onShowQr: (() -> Unit)? = null,
) {
    val viewModel: ServerScanViewerViewModel =
        viewModel(key = "viewer-${target.recordId}-$token", factory = ServerScanViewerViewModel.factory(target))
    val activity = LocalActivity.current
    DisposableEffect(viewModel) {
        viewModel.start()
        // Leaving the screen stops its downloads; turning the phone doesn't.
        onDispose { if (activity?.isChangingConfigurations != true) viewModel.close() }
    }
    BackHandler(onBack = onBack)

    HoloRepositoryTheme(role = target.role, darkTheme = true) {
        HoloScreen(
            title = target.title,
            onBack = onBack,
            actions = {
                if (onShowQr != null) {
                    IconButton(onClick = onShowQr) { Icon(Icons.Outlined.QrCode, contentDescription = "Show QR to patient") }
                }
            },
        ) { padding ->
            Viewer(viewModel, Modifier.padding(padding))
        }
    }
}

@Composable
private fun Viewer(viewModel: ServerScanViewerViewModel, modifier: Modifier) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val page by viewModel.bridge.state.collectAsStateWithLifecycle()
    val target = viewModel.target
    val isPatient = target.role == AppRole.Patient
    val showingModel = state.hasModel && page.loadedCaseId == target.recordId && page.loadError == null

    Box(modifier.fillMaxSize().background(HoloTheme.colors.viewerBackground)) {
        key(state.webViewKey) {
            ViewerWebView(
                serverFilesDir = viewModel.serverFilesDir,
                accessibilityText = if (isPatient) "3D picture of your scan" else "${target.title}, 3D view",
                bridge = viewModel.bridge,
                modifier = Modifier.fillMaxSize(),
                onRenderProcessGone = viewModel::rendererGone,
            )
        }

        Column(
            Modifier.align(Alignment.TopCenter).fillMaxWidth().padding(Spacing.s),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            if (!isPatient) {
                Text(
                    subtitle(state), style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
                )
            }
            val tapped = viewModel.tapped(page.tappedStructureId)
            if (tapped != null && showingModel) {
                val name = if (isPatient) tapped.patientName else tapped.name
                Capsule(name, Modifier.semantics {
                    contentDescription = if (isPatient) "You tapped: $name" else "Selected structure: $name"
                    liveRegion = LiveRegionMode.Polite
                })
            }
        }

        Status(state, page, isPatient, onRetry = viewModel::retry, modifier = Modifier.fillMaxSize())

        if (showingModel) {
            TextButton(
                onClick = viewModel::resetView,
                modifier = Modifier.align(Alignment.BottomStart).padding(Spacing.s).heightIn(min = MinTouchTarget),
            ) {
                Icon(Icons.Outlined.Restore, contentDescription = null)
                Text("Reset view", modifier = Modifier.padding(start = Spacing.s))
            }
        }
    }
}

private fun subtitle(state: ServerScanViewerViewModel.UiState): String = when (state.phase) {
    Phase.Organs -> {
        val count = state.studyModel?.structures?.size ?: 0
        "From the HoloRepository server · $count ${if (count == 1) "structure" else "structures"}"
    }
    Phase.WholeModel -> "From the HoloRepository server · whole model (organs couldn't be separated)"
    else -> "From the HoloRepository server"
}

/** Loading and failure over the page; nothing once the model shows. */
@Composable
private fun Status(
    state: ServerScanViewerViewModel.UiState,
    page: ViewerBridge.State,
    isPatient: Boolean,
    onRetry: () -> Unit,
    modifier: Modifier,
) {
    val phase = state.phase
    when {
        phase is Phase.Failed -> Failure(if (isPatient) "Can't show your scan" else "Can't show this scan", phase.message, onRetry, modifier)
        page.loadError != null && state.hasModel ->
            Failure(if (isPatient) "Can't show your scan" else "Can't show this scan",
                    if (isPatient) "Your phone couldn't draw the 3D picture." else page.loadError, onRetry, modifier)
        phase is Phase.Loading -> Progress(loadingText(phase.stage, isPatient), phase.stage?.fraction, modifier)
        page.loadedCaseId == null -> Progress(if (isPatient) "Getting your 3D picture ready…" else "Loading 3D model…", null, modifier)
    }
}

private fun loadingText(stage: Stage?, isPatient: Boolean): String = when {
    stage == null -> if (isPatient) "Getting your scan…" else "Getting the scan…"
    isPatient -> "Getting your 3D picture ready…"
    stage is Stage.DownloadingModel -> "Downloading 3D model…"
    else -> "Separating organs…"
}

@Composable
private fun Progress(text: String, fraction: Double?, modifier: Modifier) {
    Column(
        modifier.padding(Spacing.l).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Spacing.m, Alignment.CenterVertically),
    ) {
        if (fraction != null) {
            LinearProgressIndicator(progress = { fraction.toFloat() }, modifier = Modifier.widthIn(max = ProgressWidth).fillMaxWidth())
            Text("$text ${(fraction * 100).toInt()}%", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        } else {
            CircularProgressIndicator()
            Text(text, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Failure(title: String, message: String, onRetry: () -> Unit, modifier: Modifier) {
    Box(modifier.background(HoloTheme.colors.viewerBackground), contentAlignment = Alignment.Center) {
        MessageState(Icons.Outlined.WarningAmber, title, message, actionLabel = "Try again", onAction = onRetry)
    }
}

/** A name over the viewer, e.g. the structure tapped. */
@Composable
internal fun Capsule(text: String, modifier: Modifier = Modifier) {
    Surface(shape = RoundedCornerShape(Radius.button * 2), color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.85f), modifier = modifier) {
        Text(
            text, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s),
        )
    }
}

private val ProgressWidth = 240.dp
