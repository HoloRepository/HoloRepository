package uk.ac.ucl.holorepository.features.patient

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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.outlined.Restore
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.viewer.ViewerWebView
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel.Phase
import uk.ac.ucl.holorepository.features.viewer.ViewerStatus
import uk.ac.ucl.holorepository.features.viewer.ViewerTarget
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** Large touch targets for the patient's two buttons (iOS bottom bar buttons). */
private val PatientButtonHeight = 56.dp

/** Tall text scrolls inside the card so the model stays visible (iOS: at most 260 pt). */
private val CardMaxHeight = 260.dp

/**
 * The patient's simple 3D view of a scan opened by QR code (iOS `GuidedViewerView`): always dark, the main organs
 * first (bones and muscles hidden until "Show more"), a plain-language card, and the name of whatever is tapped. No
 * slices, volumes, opacity, structure lists, measure or pins: those are clinician tools.
 */
@Composable
fun GuidedViewerScreen(
    target: ViewerTarget,
    /** Changes for each opening, so a new opening of the same scan starts afresh. */
    token: Long,
    onBack: () -> Unit,
) {
    val viewModel: ServerScanViewerViewModel =
        viewModel(key = "guided-${target.recordId}-$token", factory = ServerScanViewerViewModel.factory(target))
    val activity = LocalActivity.current
    DisposableEffect(viewModel) {
        viewModel.start()
        // Leaving the screen stops its downloads; turning the phone doesn't.
        onDispose { if (activity?.isChangingConfigurations != true) viewModel.close() }
    }
    BackHandler(onBack = onBack)

    HoloRepositoryTheme(role = AppRole.Patient, darkTheme = true) {
        // The server's current name: the doctor may have renamed the scan since it was saved.
        val state by viewModel.state.collectAsStateWithLifecycle()
        HoloScreen(title = state.name?.takeIf { it.isNotBlank() } ?: target.title, onBack = onBack) { padding ->
            Guided(viewModel, Modifier.padding(padding))
        }
    }
}

@Composable
private fun Guided(viewModel: ServerScanViewerViewModel, modifier: Modifier) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val page by viewModel.bridge.state.collectAsStateWithLifecycle()
    val target = viewModel.target
    val showingModel = state.hasModel && page.loadedCaseId == target.recordId && page.loadError == null
    val tapped = state.organs?.let { organs ->
        // Read the selection so a part hidden by "Show more" off stops being named.
        val selection by organs.selection.collectAsStateWithLifecycle()
        viewModel.tapped(page.tappedStructureId)?.takeIf { it.id in selection.visibleIds }
    }

    val view = LocalView.current
    LaunchedEffect(tapped?.patientName) { tapped?.let { view.announceForAccessibility(it.patientName) } }

    Box(modifier.fillMaxSize().background(HoloTheme.colors.viewerBackground)) {
        androidx.compose.runtime.key(state.webViewKey) {
            ViewerWebView(
                serverFilesDir = viewModel.serverFilesDir,
                accessibilityText = "3D picture of your scan",
                bridge = viewModel.bridge,
                modifier = Modifier.fillMaxSize(),
                onRenderProcessGone = viewModel::rendererGone,
            )
        }
        ViewerStatus(state, page, isPatient = true, onRetry = viewModel::retry, modifier = Modifier.fillMaxSize())

        if (tapped != null && showingModel) {
            TappedCapsule(tapped, Modifier.align(Alignment.TopCenter).padding(Spacing.s))
        }

        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            if (showingModel) {
                ExplanationCard(
                    tapped = tapped,
                    wholeModel = state.phase == Phase.WholeModel,
                    showingMore = state.showingMore,
                    modifier = Modifier.padding(horizontal = Spacing.m),
                )
            }
            GuidedToolbar(
                showingMore = state.showingMore,
                canShowMore = state.organs != null && showingModel,
                canReset = showingModel,
                onShowMore = viewModel::setShowingMore,
                onReset = viewModel::resetView,
            )
        }
    }
}

/** The name of the part tapped (iOS: "You tapped: …"). */
@Composable
private fun TappedCapsule(structure: Structure, modifier: Modifier) {
    Surface(
        shape = RoundedCornerShape(Radius.button * 2),
        color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.85f),
        modifier = modifier.semantics {
            contentDescription = "You tapped: ${structure.patientName}"
            liveRegion = LiveRegionMode.Polite
        },
    ) {
        Text(
            structure.patientName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s),
        )
    }
}

/** What the patient is looking at, in plain words (the iOS card's text). */
@Composable
private fun ExplanationCard(tapped: Structure?, wholeModel: Boolean, showingMore: Boolean, modifier: Modifier) {
    val title = tapped?.patientName ?: "What you're looking at"
    val text = when {
        tapped != null -> "This part was found in your scan. Your doctor can tell you more about it."
        wholeModel -> "This is a 3D picture made from your scan."
        showingMore -> "This is a 3D picture made from your scan, showing everything it found."
        else -> "This is a 3D picture made from your scan. It shows your main organs; tap Show more to see bones and muscles too."
    }
    HoloCard(modifier.heightIn(max = CardMaxHeight).semantics(mergeDescendants = true) {}) {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(text, style = MaterialTheme.typography.bodyLarge)
            if (tapped == null) {
                Text(
                    if (wholeModel) "Drag to turn it. Pinch to zoom." else "Drag to turn it. Pinch to zoom. Tap a part to see its name.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/** "Show more" (on/off) and "Reset view", large and labelled (the iOS bottom bar). */
@Composable
private fun GuidedToolbar(
    showingMore: Boolean,
    canShowMore: Boolean,
    canReset: Boolean,
    onShowMore: (Boolean) -> Unit,
    onReset: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().padding(Spacing.m),
        horizontalArrangement = Arrangement.spacedBy(Spacing.s),
    ) {
        val showMoreSemantics = Modifier.semantics {
            contentDescription = "Show more of your body"
            role = Role.Switch
            toggleableState = ToggleableState(showingMore)
            stateDescription = if (showingMore) "Now showing everything in the scan."
                               else "Now showing the main organs. Bones and muscles are hidden."
        }
        val showMoreModifier = Modifier.weight(1f).heightIn(min = PatientButtonHeight).then(showMoreSemantics)
        if (showingMore) {
            FilledTonalButton(onClick = { onShowMore(false) }, enabled = canShowMore, modifier = showMoreModifier) {
                Icon(Icons.Filled.Visibility, contentDescription = null)
                Text("Show more", modifier = Modifier.padding(start = Spacing.s))
            }
        } else {
            OutlinedButton(onClick = { onShowMore(true) }, enabled = canShowMore, modifier = showMoreModifier) {
                Icon(Icons.Outlined.Visibility, contentDescription = null)
                Text("Show more", modifier = Modifier.padding(start = Spacing.s))
            }
        }
        TextButton(
            onClick = onReset,
            enabled = canReset,
            contentPadding = ButtonDefaults.TextButtonWithIconContentPadding,
            modifier = Modifier.weight(1f).heightIn(min = PatientButtonHeight).semantics {
                contentDescription = "Reset view. Turns the picture back to the start."
            },
        ) {
            Icon(Icons.Outlined.Restore, contentDescription = null)
            Text("Reset view", modifier = Modifier.padding(start = Spacing.s))
        }
    }
}
