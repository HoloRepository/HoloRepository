package uk.ac.ucl.holorepository.features.viewer

import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.RadioButton
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.heading
import uk.ac.ucl.holorepository.core.viewer.CameraSide
import uk.ac.ucl.holorepository.core.viewer.WindowPreset
import uk.ac.ucl.holorepository.features.scans.RenameScanDialog
import uk.ac.ucl.holorepository.features.scans.ScanActionFailedDialog
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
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
import androidx.compose.material.icons.automirrored.outlined.FormatListBulleted
import androidx.compose.material.icons.outlined.FormatListNumbered
import androidx.compose.material.icons.outlined.AddLocationAlt
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material.icons.outlined.QrCode
import androidx.compose.material.icons.outlined.Restore
import androidx.compose.material.icons.outlined.Straighten
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.data.ServerScanLoader.Stage
import uk.ac.ucl.holorepository.core.model.AppRole
import kotlin.math.roundToInt
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge
import uk.ac.ucl.holorepository.core.viewer.ViewerView
import uk.ac.ucl.holorepository.core.viewer.ViewerWebView
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel.Phase
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel.PinEditor
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerViewModel.SliceState
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * The doctor's viewer for a server scan (iOS `ServerScanViewerView`), always dark: Axial / Coronal / Sagittal / 3D,
 * organs in 3D (Structures, Find), tap to name, Measure, pins, Show QR to patient. Loading, failure (Try again) and
 * server-unreachable states cover the page. The patient's view is `features/patient/GuidedViewerScreen`, on the same
 * ViewModel.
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

    val state by viewModel.state.collectAsStateWithLifecycle()
    var renaming by rememberSaveable { mutableStateOf(false) }
    HoloRepositoryTheme(role = target.role, darkTheme = true) {
        HoloScreen(
            title = state.name?.takeIf { it.isNotBlank() } ?: target.title,
            onBack = onBack,
            actions = {
                if (target.role == AppRole.Doctor) {
                    IconButton(onClick = { renaming = true }, enabled = !state.savingName) {
                        Icon(Icons.Outlined.Edit, contentDescription = "Rename the scan on the server, for everyone using it")
                    }
                }
                if (onShowQr != null) {
                    IconButton(onClick = onShowQr) { Icon(Icons.Outlined.QrCode, contentDescription = "Show QR to patient") }
                }
            },
        ) { padding ->
            Viewer(viewModel, Modifier.padding(padding))
        }
        if (renaming) {
            RenameScanDialog(state.name, onRename = viewModel::rename, onDismiss = { renaming = false })
        }
        state.renameError?.let { ScanActionFailedDialog("Can't rename this scan", it, onDismiss = viewModel::dismissRenameError) }
    }
}

@Composable
private fun Viewer(viewModel: ServerScanViewerViewModel, modifier: Modifier) {
    val view = LocalView.current
    DisposableEffect(viewModel) {
        viewModel.onMeasured = { view.announceForAccessibility("Measured ${"%.1f".format(it.distance)} millimetres") }
        viewModel.onAnnounce = { view.announceForAccessibility(it) }
        onDispose { viewModel.onMeasured = null; viewModel.onAnnounce = null }
    }
    val state by viewModel.state.collectAsStateWithLifecycle()
    val page by viewModel.bridge.state.collectAsStateWithLifecycle()
    val target = viewModel.target
    val isPatient = target.role == AppRole.Patient
    val showingModel = state.hasModel && page.loadedCaseId == target.recordId && page.loadError == null
    // Tapping a structure in 3D finds it in the Structures list (doctor).
    LaunchedEffect(page.tapCount) { viewModel.findTapped(page.tapCount, page.tappedStructureId) }

    Box(modifier.fillMaxSize().background(HoloTheme.colors.viewerBackground)) {
        key(state.webViewKey) {
            ViewerWebView(
                serverFilesDir = viewModel.serverFilesDir,
                accessibilityText = if (isPatient) "3D picture of your scan" else "${viewModel.title}, ${state.view.spokenName} view",
                bridge = viewModel.bridge,
                modifier = Modifier.fillMaxSize(),
                onRenderProcessGone = viewModel::rendererGone,
            )
        }

        // Under the header, so the view switcher stays usable (e.g. back to 3D when the CT can't be shown).
        if (state.view.needsCt && state.hasModel) {
            SliceStatus(state.slices, page, onRetry = viewModel::retrySlices, modifier = Modifier.fillMaxSize())
        } else {
            ViewerStatus(state, page, isPatient, onRetry = viewModel::retry, modifier = Modifier.fillMaxSize())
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
                ViewSwitcher(state.view, enabled = showingModel, onSelect = viewModel::setView)
            }
            val tapped = viewModel.tapped(page.tappedStructureId)
            val highlighted = state.organs?.let { organs ->
                val selection by organs.selection.collectAsStateWithLifecycle()
                organs.structure(selection.highlightedId)
            }
            if (state.measuring) {
                val text = state.lastMeasured?.let { "Last: ${"%.1f".format(it.distance)} mm · drag to measure again" }
                    ?: "Drag across the slice to measure"
                Capsule(text)
            } else if (highlighted != null && showingModel && !isPatient) {
                HighlightCapsule(highlighted.name, onStop = { state.organs?.highlight(null) })
            } else if (tapped != null && showingModel && !state.view.isSlice) {
                val name = if (isPatient) tapped.patientName else tapped.name
                Capsule(name, Modifier.semantics {
                    contentDescription = if (isPatient) "You tapped: $name" else "Selected structure: $name"
                    liveRegion = LiveRegionMode.Polite
                })
            }
        }

        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            if (state.view.isSlice && page.slicesLoaded && page.slicesError == null) {
                SliceSlider(state.view, page.slicePosition, onChange = viewModel::setSlicePosition)
            }
            if (!isPatient) {
                val canAnnotate = state.view.isSlice && page.slicesLoaded && page.slicesError == null
                DoctorToolbar {
                    ToolButton(
                        Icons.AutoMirrored.Outlined.FormatListBulleted, "Structures", enabled = state.organs != null && showingModel,
                        onClick = { viewModel.showStructures(true) },
                    )
                    ToolButton(
                        Icons.Outlined.Straighten, "Measure", enabled = canAnnotate, selected = state.measuring,
                        hint = if (state.measuring) "On. Drag across the slice to measure; tap again to stop."
                               else "Off. On a slice, drag to measure a distance in millimetres.",
                        onClick = { viewModel.setMeasuring(!state.measuring) },
                    )
                    ToolButton(
                        Icons.Outlined.AddLocationAlt, "Add pin", enabled = canAnnotate && page.crosshairMm != null,
                        onClick = viewModel::addPin,
                    )
                    ToolButton(
                        Icons.Outlined.FormatListNumbered, "Pins", spokenLabel = "Pins and measurements", enabled = showingModel,
                        onClick = { viewModel.showAnnotations(true) },
                    )
                    DisplayMenu(state, enabled = showingModel, viewModel = viewModel)
                    ToolButton(Icons.Outlined.Restore, "Reset view", enabled = showingModel, onClick = viewModel::resetView)
                }
            }
        }
    }

    if (!isPatient) {
        Annotations(viewModel, state)
        val organs = state.organs
        if (state.showingStructures && organs != null) StructuresSheet(organs, onDismiss = { viewModel.showStructures(false) })
    }
}

/** The pin sheet and the pins and measurements list (doctor). */
@Composable
private fun Annotations(viewModel: ServerScanViewerViewModel, state: ServerScanViewerViewModel.UiState) {
    val annotations by viewModel.annotations.annotations.collectAsStateWithLifecycle()
    when (val editor = state.pinEditor) {
        is PinEditor.New -> PinNoteSheet(
            pin = null, structureName = editor.structureId?.let(viewModel::structureName),
            onSave = viewModel::savePin, onDelete = {}, onDismiss = viewModel::dismissPinEditor,
        )
        is PinEditor.Edit -> PinNoteSheet(
            pin = editor.pin, structureName = editor.pin.structureId?.let(viewModel::structureName),
            onSave = viewModel::savePin, onDelete = { viewModel.deletePin(editor.pin) },
            onDismiss = viewModel::dismissPinEditor,
        )
        null -> Unit
    }
    if (state.showingAnnotations) {
        AnnotationsSheet(
            annotations = annotations,
            structureName = viewModel::structureName,
            onShowPin = viewModel::show,
            onEditPin = viewModel::editPin,
            onDeletePin = viewModel::deletePin,
            onShowMeasurement = viewModel::show,
            onDeleteMeasurement = { viewModel.deleteMeasurement(it) },
            onClearMeasurements = { viewModel.clearMeasurements() },
            onDismiss = { viewModel.showAnnotations(false) },
        )
    }
}

/** The doctor's tools under the view (as iOS's bottom toolbar). */
@Composable
private fun DoctorToolbar(content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    Surface(color = HoloTheme.colors.viewerBackground, modifier = Modifier.fillMaxWidth().padding(top = Spacing.s)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Spacing.xs), verticalAlignment = Alignment.Top, content = content)
    }
}

/**
 * An icon with its label under it, sharing the toolbar's width equally (labels wrap to two lines); `selected` marks a
 * tool that is on, and `hint` (TalkBack's state) says so.
 */
@Composable
private fun androidx.compose.foundation.layout.RowScope.ToolButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    enabled: Boolean,
    onClick: () -> Unit,
    selected: Boolean? = null,
    hint: String? = null,
    /** What TalkBack reads, when the label under the icon is shortened to fit. */
    spokenLabel: String = label,
) {
    val colour = when {
        !enabled -> MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f)
        selected == true -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurface
    }
    Column(
        Modifier
            .weight(1f)
            .heightIn(min = MinTouchTarget)
            .clip(RoundedCornerShape(Radius.button))
            .then(
                if (selected != null) Modifier.toggleable(selected, enabled = enabled, role = Role.Switch) { onClick() }
                else Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            )
            .semantics { if (hint != null) stateDescription = hint }
            .padding(horizontal = Spacing.xs, vertical = Spacing.xs),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, contentDescription = null, tint = colour)
        Text(
            label, style = MaterialTheme.typography.labelSmall, color = colour, maxLines = 2, textAlign = TextAlign.Center,
            modifier = Modifier.semantics { contentDescription = spokenLabel },
        )
    }
}

/**
 * Display (as iOS's menu): brightness and contrast presets and organ colours for the slices, and Look from for the 3D
 * model.
 */
@Composable
private fun androidx.compose.foundation.layout.RowScope.DisplayMenu(
    state: ServerScanViewerViewModel.UiState,
    enabled: Boolean,
    viewModel: ServerScanViewerViewModel,
) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.weight(1f)) {
        Row {
            ToolButton(
                Icons.Outlined.Tune, "Display", enabled = enabled,
                hint = if (state.view.needsCt) "Brightness and contrast, and the organ colours on the slices."
                       else "Turns the 3D model to look from one side.",
                onClick = { open = true },
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            if (state.view.needsCt) {
                MenuHeading("Brightness and contrast")
                WindowPreset.entries.forEach { preset ->
                    DropdownMenuItem(
                        text = { Text(preset.displayName) },
                        leadingIcon = { RadioButton(selected = preset == state.windowPreset, onClick = null) },
                        onClick = { open = false; viewModel.setWindow(preset) },
                    )
                }
                DropdownMenuItem(
                    text = { Text("Organ colours") },
                    leadingIcon = { Checkbox(checked = state.showsColours, onCheckedChange = null) },
                    onClick = { open = false; viewModel.setShowsColours(!state.showsColours) },
                )
            }
            if (state.view.showsModel) {
                if (state.view.needsCt) HorizontalDivider()
                MenuHeading("Look from")
                CameraSide.entries.forEach { side ->
                    DropdownMenuItem(
                        text = { Text(side.displayName) },
                        onClick = { open = false; viewModel.lookFrom(side) },
                        modifier = Modifier.semantics { contentDescription = "Look from ${side.spokenName}" },
                    )
                }
            }
        }
    }
}

@Composable
private fun MenuHeading(text: String) {
    Text(text, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
         modifier = Modifier.padding(horizontal = Spacing.m, vertical = Spacing.xs).semantics { heading() })
}

/** Axial · Coronal · Sagittal · 3D · All: one large view, or all four in a grid (as iOS's segmented picker). */
@Composable
private fun ViewSwitcher(view: ViewerView, enabled: Boolean, onSelect: (ViewerView) -> Unit) {
    val options = ViewerView.entries
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = Spacing.s)) {
        options.forEachIndexed { index, option ->
            SegmentedButton(
                selected = option == view,
                onClick = { onSelect(option) },
                enabled = enabled,
                shape = SegmentedButtonDefaults.itemShape(index, options.size),
                icon = {},
                modifier = Modifier.heightIn(min = MinTouchTarget),
            ) { Text(option.displayName, maxLines = 1, modifier = Modifier.semantics { contentDescription = option.spokenName }) }
        }
    }
}

/** The CT's download and opening over a slice view; nothing once it shows. */
@Composable
private fun SliceStatus(slices: SliceState, page: ViewerBridge.State, onRetry: () -> Unit, modifier: Modifier) {
    when {
        page.slicesError != null -> Failure("Can't show the CT", page.slicesError, onRetry, modifier)
        page.slicesLoaded -> Unit
        else -> when (slices) {
            SliceState.NotStarted, SliceState.Opening -> Progress("Opening the CT…", null, modifier)
            is SliceState.Downloading -> Progress(
                "Downloading the CT…", slices.fraction, modifier.background(HoloTheme.colors.viewerBackground),
                note = "CT scans can be hundreds of MB. Use Wi-Fi if you can. The 3D view works meanwhile.",
            )
            SliceState.Unavailable -> Box(modifier.background(HoloTheme.colors.viewerBackground), contentAlignment = Alignment.Center) {
                MessageState(
                    Icons.Outlined.Layers, "No CT for this scan",
                    "The server has no CT file for this record, so only the 3D view is available.",
                )
            }
            is SliceState.Failed -> Failure("Can't download the CT", slices.message, onRetry, modifier)
        }
    }
}

/** Moves through the slices, 0...1 (as iOS's slider under the view). */
@Composable
private fun SliceSlider(view: ViewerView, position: Double, onChange: (Double) -> Unit) {
    Surface(
        shape = RoundedCornerShape(Radius.button),
        color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.85f),
        modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.m),
    ) {
        Row(Modifier.padding(horizontal = Spacing.m), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.Layers, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Slider(
                value = position.toFloat(),
                onValueChange = { onChange(it.toDouble()) },
                modifier = Modifier.weight(1f).padding(start = Spacing.s).semantics {
                    contentDescription = "${view.displayName} slice"
                    stateDescription = "${(position * 100).roundToInt()}%"
                },
            )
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

/** Loading and failure over the page, in each role's wording; nothing once the model shows. */
@Composable
internal fun ViewerStatus(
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
private fun Progress(text: String, fraction: Double?, modifier: Modifier, note: String? = null) {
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
        if (note != null) {
            Text(note, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                 textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Failure(title: String, message: String, onRetry: () -> Unit, modifier: Modifier) {
    Box(modifier.background(HoloTheme.colors.viewerBackground), contentAlignment = Alignment.Center) {
        MessageState(Icons.Outlined.WarningAmber, title, message, actionLabel = "Try again", onAction = onRetry)
    }
}

/** The structure found with Find, with a button to stop highlighting it (as iOS). */
@Composable
private fun HighlightCapsule(name: String, onStop: () -> Unit) {
    Surface(shape = RoundedCornerShape(Radius.button * 2), color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.85f)) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = Spacing.m)) {
            Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            IconButton(onClick = onStop) {
                Icon(Icons.Filled.Cancel, contentDescription = "Stop highlighting $name", tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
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
