package uk.ac.ucl.holorepository.features.patient

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.features.qr.LinksViewModel
import uk.ac.ucl.holorepository.features.qr.ScanQrScreen
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerScreen
import uk.ac.ucl.holorepository.features.viewer.ViewerTarget
import kotlinx.serialization.Serializable
import uk.ac.ucl.holorepository.ui.components.ComingSoonScreen
import uk.ac.ucl.holorepository.ui.components.RoleTabs
import uk.ac.ucl.holorepository.ui.components.TabSpec
import uk.ac.ucl.holorepository.ui.components.selectTab
import androidx.navigation.compose.rememberNavController

@Serializable private data object MyScansTab
@Serializable private data object ScanQrTab
@Serializable private data object ReportsTab
@Serializable private data object SettingsTab

/** The patient's tabs: My scans · Scan QR · Reports · Settings (as iOS `PatientTabView`). */
@Composable
fun PatientTabs(links: LinksViewModel, settings: @Composable () -> Unit) {
    val navController = rememberNavController()
    val state by links.state.collectAsStateWithLifecycle()
    // A scan opened from Scan QR or a link is saved in My scans, then shown there.
    LaunchedEffect(state.shown?.token) { if (state.shown != null) navController.selectTab(MyScansTab) }
    RoleTabs(
        navController = navController,
        // The viewer uses the whole screen; Back returns to My scans.
        showBottomBar = state.shown == null,
        tabs = listOf(
            TabSpec(MyScansTab, "My scans", Icons.Outlined.ViewInAr) {
                val shown = state.shown
                if (shown != null) ServerScanViewerScreen(
                    ViewerTarget(shown.recordId, shown.title, shown.serverAddress, shown.record, AppRole.Patient),
                    token = shown.token,
                    onBack = links::closeShown,
                )
                else MyScansScreen(onOpen = links::show, onScanQr = { navController.selectTab(ScanQrTab) })
            },
            TabSpec(ScanQrTab, "Scan QR", Icons.Outlined.QrCodeScanner) {
                ScanQrScreen(AppRole.Patient, opening = state.opening != null, onLink = links::openFromScanQr)
            },
            TabSpec(ReportsTab, "Reports", Icons.Outlined.Description) {
                ComingSoonScreen("Reports", Icons.Outlined.Description,
                                 "Easy-to-read reports about your scans will be shown here. This isn't ready yet.")
            },
            TabSpec(SettingsTab, "Settings", Icons.Outlined.Settings, settings),
        )
    )
}
