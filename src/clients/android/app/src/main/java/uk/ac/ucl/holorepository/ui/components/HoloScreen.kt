package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import uk.ac.ucl.holorepository.ui.theme.HoloTheme

/**
 * A screen with a title bar on the app background (as an iOS screen with a navigation title). The bottom inset is
 * left to the tab bar around it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HoloScreen(
    title: String,
    modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit = {},
    snackbarHostState: SnackbarHostState = remember { SnackbarHostState() },
    content: @Composable (PaddingValues) -> Unit,
) {
    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(
                title = { Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
                actions = actions,
                colors = TopAppBarDefaults.topAppBarColors(containerColor = HoloTheme.colors.background),
            )
        },
        snackbarHost = { SnackbarHost(snackbarHostState) },
        containerColor = HoloTheme.colors.background,
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        content = content,
    )
}
