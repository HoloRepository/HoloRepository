package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.navigation.NavController
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.NavHostController
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import uk.ac.ucl.holorepository.ui.theme.HoloTheme

/** One tab of a role's bottom bar: its route (a @Serializable object), label, icon and screen. */
class TabSpec(
    val route: Any,
    val label: String,
    val icon: ImageVector,
    val content: @Composable () -> Unit,
)

/**
 * A role's tabs: a bottom navigation bar and the selected tab's screen (as iOS `TabView`). Each tab keeps its
 * state when another is selected, and reselecting a tab returns to its first screen.
 */
@Composable
fun RoleTabs(
    tabs: List<TabSpec>,
    navController: NavHostController = rememberNavController(),
    /** False while a full-screen view (the viewer) shows, as iOS hides its tab bar there. */
    showBottomBar: Boolean = true,
) {
    val backStackEntry by navController.currentBackStackEntryAsState()
    val destination = backStackEntry?.destination
    Scaffold(
        containerColor = HoloTheme.colors.background,
        bottomBar = {
            if (showBottomBar) NavigationBar(containerColor = HoloTheme.colors.card) {
                tabs.forEach { tab ->
                    val selected = destination?.hasRoute(tab.route::class) == true
                    NavigationBarItem(
                        selected = selected,
                        onClick = { navController.selectTab(tab.route) },
                        icon = { Icon(tab.icon, contentDescription = null) },
                        // The smaller label style, so five labels such as "Video Meeting" fit on a phone.
                        label = {
                            Text(tab.label, style = MaterialTheme.typography.labelSmall, maxLines = 1,
                                 overflow = TextOverflow.Ellipsis)
                        },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = MaterialTheme.colorScheme.primary,
                            selectedTextColor = MaterialTheme.colorScheme.primary,
                        ),
                    )
                }
            }
        },
    ) { padding ->
        NavHost(navController, startDestination = tabs.first().route, modifier = Modifier.padding(padding)) {
            tabs.forEach { tab ->
                composable(tab.route::class) { Box(Modifier.fillMaxSize()) { tab.content() } }
            }
        }
    }
}

/** Shows a tab, as if its item in the bottom bar was tapped (e.g. after a QR code opens a scan). */
fun NavController.selectTab(route: Any) {
    navigate(route) {
        popUpTo(graph.findStartDestination().id) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
}
