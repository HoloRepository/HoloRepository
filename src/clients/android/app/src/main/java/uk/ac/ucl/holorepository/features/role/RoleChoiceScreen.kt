package uk.ac.ucl.holorepository.features.role

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.MedicalServices
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.tooling.preview.PreviewLightDark
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * First screen: choose the doctor or the patient side of the app. A demo choice, not a sign-in: the server has no
 * accounts, so it is labelled that way (as iOS `RoleChoiceView`).
 */
@Composable
fun RoleChoiceScreen(onChoose: (AppRole) -> Unit) {
    HoloScreen(title = "HoloRepository") { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.m),
        ) {
            Text("Choose a view to try", style = MaterialTheme.typography.titleMedium,
                 fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() })

            RoleCard(
                role = AppRole.Doctor, icon = Icons.Outlined.MedicalServices, tint = HoloTheme.colors.doctorAccent,
                text = "Open scans from the HoloRepository server in 2D and 3D, and show a scan to a patient with a QR code.",
            ) { onChoose(AppRole.Doctor) }

            RoleCard(
                role = AppRole.Patient, icon = Icons.Outlined.Person, tint = HoloTheme.colors.patientAccent,
                text = "Scan the QR code your doctor shows you, then look at your scan in 3D.",
            ) { onChoose(AppRole.Patient) }

            Row(horizontalArrangement = Arrangement.spacedBy(Spacing.s)) {
                Icon(Icons.Outlined.Info, contentDescription = null,
                     tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(
                    "This is a demo choice, not a sign-in. The server has no accounts, so anyone can choose either view. You can switch in Settings.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/** One role as a large tappable card. */
@Composable
private fun RoleCard(role: AppRole, icon: ImageVector, tint: Color, text: String, onClick: () -> Unit) {
    val label = "${role.displayName}. $text"
    HoloCard(
        modifier = Modifier
            .clip(RoundedCornerShape(Radius.card))
            .clickable(onClick = onClick)
            .clearAndSetSemantics {
                contentDescription = label
                this.role = Role.Button
                onClick(label = "Open the ${role.displayName.lowercase()} view") { onClick(); true }
            },
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.m), verticalAlignment = Alignment.Top) {
            Icon(icon, contentDescription = null, tint = tint,
                 modifier = Modifier.sizeIn(minWidth = MinTouchTarget, minHeight = MinTouchTarget).padding(Spacing.s))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
                Text(role.displayName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text(text, style = MaterialTheme.typography.bodyMedium,
                     color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                 tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.align(Alignment.CenterVertically))
        }
    }
}

@PreviewLightDark
@Composable
private fun RoleChoiceScreenPreview() {
    HoloRepositoryTheme { RoleChoiceScreen(onChoose = {}) }
}
