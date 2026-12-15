package uk.ac.ucl.holorepository.features.viewer

import androidx.compose.material.icons.outlined.CenterFocusWeak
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
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * The scan's structures by group (iOS `StructuresSheet`): search ("Find an organ"), Show all / Show relevant, tap a
 * name to show only it, Find (highlight it and move the slices to it), show/hide each, and opacity per group. Changes
 * go to the page straight away, so the slices and 3D stay in step. Find closes the sheet so the result shows (on iOS
 * the sheet stays half open over the viewer).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StructuresSheet(model: StudyViewerModel, onDismiss: () -> Unit) {
    val selection by model.selection.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    val groups = model.groups.map { group -> group to model.studyModel.structures(group).filter { StudyViewerModel.matches(it, query) } }
        .filter { it.second.isNotEmpty() }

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
            OutlinedButton(onClick = model::showAll, modifier = Modifier.weight(1f).heightIn(min = MinTouchTarget)) { Text("Show all") }
            OutlinedButton(onClick = model::showRelevant, modifier = Modifier.weight(1f).heightIn(min = MinTouchTarget)) { Text("Show relevant") }
        }
        if (groups.isEmpty()) {
            MessageState(
                Icons.Outlined.Search, "No Results for “${query.trim()}”", "Check the spelling or try a new search.",
                modifier = Modifier.padding(bottom = Spacing.xl),
            )
            return@ModalBottomSheet
        }
        LazyColumn(
            Modifier.fillMaxWidth().padding(horizontal = Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            items(groups, key = { it.first.name }) { (group, structures) ->
                Column {
                    SectionHeader(group.displayName)
                    HoloCard {
                        structures.forEachIndexed { index, structure ->
                            if (index > 0) HorizontalDivider(color = HoloTheme.colors.cardBorder)
                            StructureRow(
                                structure = structure,
                                isVisible = structure.id in selection.visibleIds,
                                isHighlighted = structure.id == selection.highlightedId,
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
                            )
                        }
                        if (group.hasAdjustableOpacity && query.isBlank()) {
                            HorizontalDivider(color = HoloTheme.colors.cardBorder)
                            OpacityRow(group, selection.opacity[group] ?: 1.0) { model.setOpacity(it, group) }
                        }
                    }
                }
            }
            item { Spacer(Modifier.heightIn(min = Spacing.xl)) }
        }
    }
}

/** Colour dot, name and volume (tap to show only this one), a Find button to highlight it, and an eye button to show or hide it. */
@Composable
private fun StructureRow(
    structure: Structure,
    isVisible: Boolean,
    isHighlighted: Boolean,
    isolate: () -> Unit,
    highlight: () -> Unit,
    toggle: () -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier
                .weight(1f)
                .heightIn(min = MinTouchTarget)
                .clickable(onClickLabel = "Show only this structure", onClick = isolate)
                .semantics {
                    contentDescription = listOfNotNull(
                        structure.name, structure.volumeML?.let(::volumeSpoken), if (isVisible) "shown" else "hidden",
                    ).joinToString(", ")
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
            Text(
                structure.name,
                style = MaterialTheme.typography.bodyLarge,
                color = if (isVisible) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
            structure.volumeML?.let {
                Text(
                    volumeText(it),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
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

/** Opacity slider for a whole group. */
@Composable
private fun OpacityRow(group: StructureGroup, value: Double, onChange: (Double) -> Unit) {
    val percent = "${(value * 100).roundToInt()}%"
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.xs)) {
        Row {
            Text("Opacity", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            Text(percent, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Slider(
            value = value.toFloat(),
            onValueChange = { onChange(it.toDouble()) },
            modifier = Modifier.semantics {
                contentDescription = "${group.displayName} opacity"
                stateDescription = percent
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
