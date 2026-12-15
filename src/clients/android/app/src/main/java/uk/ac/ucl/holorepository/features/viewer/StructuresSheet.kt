package uk.ac.ucl.holorepository.features.viewer

import androidx.compose.material.icons.outlined.CenterFocusWeak
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.TriStateCheckbox
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.state.ToggleableState
import uk.ac.ucl.holorepository.core.model.StructureGroupList
import uk.ac.ucl.holorepository.core.model.StructurePart
import androidx.compose.material.icons.filled.CenterFocusStrong
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import java.text.DecimalFormat
import kotlin.math.roundToInt
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * The scan's structures by group, with parts (vertebrae, ribs, lung lobes, heart) inside them (iOS `StructuresSheet`):
 * search ("Find an organ", by the start of any word), Show all / Show relevant / Hide all (or Show these / Hide these
 * for what a search found), a tick box per group and part, tap a name to show only it, Find (highlight it and move
 * the slices to it), show/hide each, opacity per group (slider) and per structure (touch and hold). A structure
 * tapped in 3D ([StudyViewerModel.Selection.focusedId]) is scrolled to and marked. Find closes the sheet so the
 * result shows (on iOS the sheet stays half open over the viewer).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StructuresSheet(model: StudyViewerModel, onDismiss: () -> Unit) {
    val selection by model.selection.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    var openParts by rememberSaveable { mutableStateOf(setOf<String>()) }
    val lists = model.groupLists.mapNotNull { it.filtered(query) }
    val listed = lists.flatMap { it.allStructures }
    val listState = rememberLazyListState()

    // Rows in order, so a structure tapped in 3D can be scrolled to.
    val rows = buildList {
        for (list in lists) {
            add(SheetRow.Header(list))
            for (part in list.parts) {
                val open = part.id in openParts || query.isNotBlank()
                add(SheetRow.Part(part, open))
                if (open) part.structures.forEach { add(SheetRow.Item(it, inPart = true)) }
            }
            list.structures.forEach { add(SheetRow.Item(it, inPart = false)) }
            if (list.group.hasAdjustableOpacity && query.isBlank()) add(SheetRow.Opacity(list.group))
        }
    }

    LaunchedEffect(selection.focusedId) {
        val id = selection.focusedId ?: return@LaunchedEffect
        if (listed.none { it.id == id }) query = ""
        model.groupLists.flatMap { it.parts }.firstOrNull { part -> part.structures.any { it.id == id } }
            ?.let { openParts = openParts + it.id }
    }
    val focusedIndex = rows.indexOfFirst { it is SheetRow.Item && it.structure.id == selection.focusedId }
    LaunchedEffect(selection.focusedId, focusedIndex) {
        if (focusedIndex >= 0) listState.animateScrollToItem(focusedIndex)
    }

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Spacing.m), verticalAlignment = Alignment.CenterVertically) {
            Text("Structures", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                 modifier = Modifier.weight(1f))
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Done") }
        }
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text("Find an organ") },
            leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
            trailingIcon = {
                if (query.isNotEmpty()) {
                    IconButton(onClick = { query = "" }) { Icon(Icons.Outlined.Cancel, contentDescription = "Clear search") }
                }
            },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.m),
        )
        Row(
            Modifier.fillMaxWidth().padding(horizontal = Spacing.m, vertical = Spacing.s),
            horizontalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            val button = Modifier.weight(1f).heightIn(min = MinTouchTarget)
            if (query.isBlank()) {
                OutlinedButton(onClick = model::showAll, modifier = button) { Text("Show all", maxLines = 1) }
                OutlinedButton(onClick = model::showRelevant, modifier = button) { Text("Show relevant", maxLines = 1) }
                OutlinedButton(onClick = { model.setVisible(listed, false) }, modifier = button) { Text("Hide all", maxLines = 1) }
            } else {
                OutlinedButton(onClick = { model.setVisible(listed, true) },
                               modifier = button.semantics { contentDescription = "Show every structure the search found" }) {
                    Text("Show these")
                }
                OutlinedButton(onClick = { model.setVisible(listed, false) },
                               modifier = button.semantics { contentDescription = "Hide every structure the search found" }) {
                    Text("Hide these")
                }
            }
        }
        if (lists.isEmpty()) {
            MessageState(
                Icons.Outlined.Search, "No Results for “${query.trim()}”", "Check the spelling or try a new search.",
                modifier = Modifier.padding(bottom = Spacing.xl),
            )
            return@ModalBottomSheet
        }
        LazyColumn(Modifier.fillMaxWidth().padding(horizontal = Spacing.m), state = listState) {
            items(rows, key = { it.key }) { row ->
                when (row) {
                    is SheetRow.Header -> TickHeader(
                        name = row.list.group.displayName,
                        count = row.list.allStructures.size,
                        shown = model.shown(row.list.allStructures),
                        onClick = { model.setVisible(row.list.allStructures, model.shown(row.list.allStructures) != StudyViewerModel.Shown.All) },
                    )
                    is SheetRow.Part -> CardRow {
                        PartRow(
                            part = row.part,
                            shown = model.shown(row.part.structures),
                            isOpen = row.isOpen,
                            setShown = { model.setVisible(row.part.structures, it) },
                            toggleOpen = {
                                openParts = if (row.part.id in openParts) openParts - row.part.id else openParts + row.part.id
                            },
                        )
                    }
                    is SheetRow.Item -> CardRow(
                        marked = row.structure.id == selection.focusedId,
                        indent = row.inPart,
                    ) {
                        val structure = row.structure
                        StructureRow(
                            structure = structure,
                            isVisible = structure.id in selection.visibleIds,
                            isHighlighted = structure.id == selection.highlightedId,
                            opacity = selection.opacity(structure).takeIf { structure.group.hasAdjustableOpacity },
                            hasOwnOpacity = structure.id in selection.structureOpacity,
                            isolate = { model.isolate(structure) },
                            highlight = {
                                if (structure.id == selection.highlightedId) {
                                    model.highlight(null)
                                } else {
                                    model.highlight(structure)
                                    onDismiss()
                                }
                            },
                            toggle = { model.toggleVisibility(structure) },
                            setOpacity = { model.setOpacity(it, structure) },
                        )
                    }
                    is SheetRow.Opacity -> CardRow {
                        OpacityRow(row.group, selection.opacity[row.group] ?: 1.0, model.isOpacityMixed(row.group)) {
                            model.setOpacity(it, row.group)
                        }
                    }
                }
            }
            item { Spacer(Modifier.heightIn(min = Spacing.xl)) }
        }
    }
}

/** One row of the sheet's list. */
private sealed interface SheetRow {
    val key: String

    data class Header(val list: StructureGroupList) : SheetRow { override val key get() = "group:${list.group.name}" }
    data class Part(val part: StructurePart, val isOpen: Boolean) : SheetRow { override val key get() = "part:${part.id}" }
    data class Item(val structure: Structure, val inPart: Boolean) : SheetRow { override val key get() = "item:${structure.id}" }
    data class Opacity(val group: StructureGroup) : SheetRow { override val key get() = "opacity:${group.name}" }
}

/** A row on the card background, divided from the one above. [marked]: tapped in 3D. */
@Composable
private fun CardRow(marked: Boolean = false, indent: Boolean = false, content: @Composable () -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .background(if (marked) MaterialTheme.colorScheme.primary.copy(alpha = 0.18f) else HoloTheme.colors.card)
            .padding(start = if (indent) Spacing.m else 0.dp)
    ) {
        HorizontalDivider(color = HoloTheme.colors.cardBorder)
        content()
    }
}

/** A group's heading with a tick box: ticked when all of it is shown, a dash when some is, empty when none is. */
@Composable
private fun TickHeader(name: String, count: Int, shown: StudyViewerModel.Shown, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(top = Spacing.m)
            .heightIn(min = MinTouchTarget)
            .clickable(role = Role.Checkbox, onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = "$name, $count structures, ${shown.spoken}"
                stateDescription = shown.spoken
            },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.s),
    ) {
        TriStateCheckbox(state = shown.toggleState, onClick = null)
        Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
        Text("$count", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A part of a group (e.g. Vertebrae): tick box, name and count; tap the name to open or close it. */
@Composable
private fun PartRow(
    part: StructurePart,
    shown: StudyViewerModel.Shown,
    isOpen: Boolean,
    setShown: (Boolean) -> Unit,
    toggleOpen: () -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(MinTouchTarget).clickable(role = Role.Checkbox) { setShown(shown != StudyViewerModel.Shown.All) }
                .semantics {
                    contentDescription = if (shown == StudyViewerModel.Shown.All) "Hide all ${part.name.lowercase()}"
                                         else "Show all ${part.name.lowercase()}"
                    stateDescription = shown.spoken
                },
            contentAlignment = Alignment.Center,
        ) { TriStateCheckbox(state = shown.toggleState, onClick = null) }
        Row(
            Modifier
                .weight(1f)
                .heightIn(min = MinTouchTarget)
                .clickable(onClickLabel = if (isOpen) "Close the list" else "Open the list", onClick = toggleOpen)
                .semantics(mergeDescendants = true) {
                    contentDescription = "${part.name}, ${part.structures.size} structures, ${shown.spoken}"
                    stateDescription = if (isOpen) "open" else "closed"
                }
                .padding(end = Spacing.s),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            Text(part.name, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
            Text("${part.structures.size}", style = MaterialTheme.typography.bodyLarge,
                 color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                 tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.rotate(if (isOpen) 90f else 0f))
        }
    }
}

private val StudyViewerModel.Shown.spoken: String
    get() = when (this) {
        StudyViewerModel.Shown.All -> "all shown"
        StudyViewerModel.Shown.Some -> "some shown"
        StudyViewerModel.Shown.None -> "all hidden"
    }

private val StudyViewerModel.Shown.toggleState: ToggleableState
    get() = when (this) {
        StudyViewerModel.Shown.All -> ToggleableState.On
        StudyViewerModel.Shown.Some -> ToggleableState.Indeterminate
        StudyViewerModel.Shown.None -> ToggleableState.Off
    }

private val opacitySteps = listOf(1.0, 0.75, 0.5, 0.25, 0.1)

/**
 * Colour dot, name and volume (tap to show only this one), a Find button to highlight it, and an eye button to show
 * or hide it. Touch and hold (or the TalkBack actions) sets its own opacity in 3D (as iOS's context menu).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun StructureRow(
    structure: Structure,
    isVisible: Boolean,
    isHighlighted: Boolean,
    /** Its opacity in 3D; null for lesions, which are always solid. */
    opacity: Double?,
    hasOwnOpacity: Boolean,
    isolate: () -> Unit,
    highlight: () -> Unit,
    toggle: () -> Unit,
    setOpacity: (Double?) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val percent = opacity?.let { "${(it * 100).roundToInt()}%" }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = MinTouchTarget)
                    .combinedClickable(
                        onClickLabel = "Show only this structure",
                        onLongClickLabel = if (opacity != null) "Set its opacity" else null,
                        onLongClick = if (opacity != null) ({ menuOpen = true }) else null,
                        onClick = isolate,
                    )
                    .semantics {
                        contentDescription = listOfNotNull(
                            structure.name, structure.volumeML?.let(::volumeSpoken), if (isVisible) "shown" else "hidden",
                            opacity?.takeIf { it < 1 }?.let { "$percent opaque" },
                        ).joinToString(", ")
                        if (opacity != null) {
                            customActions = opacitySteps.map { step ->
                                CustomAccessibilityAction("Opacity ${(step * 100).roundToInt()} percent") { setOpacity(step); true }
                            } + listOfNotNull(
                                if (hasOwnOpacity) CustomAccessibilityAction("Opacity same as its group") { setOpacity(null); true } else null
                            )
                        }
                    }
                    .padding(start = Spacing.m, end = Spacing.s),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Spacing.s),
            ) {
                Box(
                    Modifier
                        .size(12.dp)
                        .background(structureColour(structure.colorHex) ?: MaterialTheme.colorScheme.outline, CircleShape)
                        .border(1.dp, HoloTheme.colors.cardBorder, CircleShape)
                )
                Column(Modifier.weight(1f)) {
                    Text(
                        structure.name,
                        style = MaterialTheme.typography.bodyLarge,
                        color = if (isVisible) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (opacity != null && opacity < 1) {
                        Text("$percent opaque", style = MaterialTheme.typography.bodySmall,
                             color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                structure.volumeML?.let {
                    Text(
                        volumeText(it),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                Text("Opacity in 3D", style = MaterialTheme.typography.labelMedium,
                     color = MaterialTheme.colorScheme.onSurfaceVariant,
                     modifier = Modifier.padding(horizontal = Spacing.m, vertical = Spacing.xs))
                opacitySteps.forEach { step ->
                    DropdownMenuItem(text = { Text("${(step * 100).roundToInt()}%") },
                                     onClick = { menuOpen = false; setOpacity(step) })
                }
                if (hasOwnOpacity) {
                    DropdownMenuItem(text = { Text("Same as its group") }, onClick = { menuOpen = false; setOpacity(null) })
                }
            }
        }
        IconButton(onClick = highlight) {
            Icon(
                if (isHighlighted) Icons.Filled.CenterFocusStrong else Icons.Outlined.CenterFocusWeak,
                contentDescription = if (isHighlighted) "Stop highlighting ${structure.name}" else "Find ${structure.name}",
                tint = if (isHighlighted) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        IconButton(onClick = toggle) {
            Icon(
                if (isVisible) Icons.Outlined.Visibility else Icons.Outlined.VisibilityOff,
                contentDescription = if (isVisible) "Hide ${structure.name}" else "Show ${structure.name}",
                tint = if (isVisible) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** Opacity slider for a whole group: it sets every structure in it. "Mixed" while they differ. */
@Composable
private fun OpacityRow(group: StructureGroup, value: Double, isMixed: Boolean, onChange: (Double) -> Unit) {
    val text = if (isMixed) "Mixed" else "${(value * 100).roundToInt()}%"
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.xs)) {
        Row {
            Text("Opacity", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Slider(
            value = value.toFloat(),
            onValueChange = { onChange(it.toDouble()) },
            modifier = Modifier.semantics {
                contentDescription = "${group.displayName} opacity"
                stateDescription = text
            },
        )
    }
}

/** As the server's viewer and the iOS and macOS apps: "1,520 mL", "4.2 mL", "< 0.1 mL". */
internal fun volumeText(ml: Double) = if (ml < 0.05) "< 0.1 mL" else "${volumeNumber(ml)} mL"

private fun volumeSpoken(ml: Double) = if (ml < 0.05) "less than 0.1 millilitres" else "${volumeNumber(ml)} millilitres"

/** One decimal below 10 mL, none above. */
private fun volumeNumber(ml: Double) = DecimalFormat(if (ml < 10) "#,##0.0" else "#,##0").format(ml)

/** A structure's own colour ("#RRGGBB", from the server or the tissue table), for its dot. */
internal fun structureColour(hex: String): Color? {
    val value = hex.removePrefix("#").takeIf { hex.length == 7 && hex.startsWith("#") }?.toLongOrNull(16) ?: return null
    return Color(0xFF000000 or value)
}
