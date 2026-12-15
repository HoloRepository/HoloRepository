package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** The app theme and background around a preview. */
@Composable
fun PreviewSurface(role: AppRole? = AppRole.Doctor, content: @Composable () -> Unit) {
    HoloRepositoryTheme(role = role) {
        Box(Modifier.background(HoloTheme.colors.background).padding(Spacing.m)) { content() }
    }
}
