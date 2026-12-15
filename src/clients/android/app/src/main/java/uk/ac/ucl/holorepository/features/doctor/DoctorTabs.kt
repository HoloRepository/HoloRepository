package uk.ac.ucl.holorepository.features.doctor

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import uk.ac.ucl.holorepository.features.qr.QrTarget
import uk.ac.ucl.holorepository.features.qr.ShowQrDialog
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.rememberNavController
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.features.qr.LinksViewModel
import uk.ac.ucl.holorepository.features.qr.ScanQrScreen
import uk.ac.ucl.holorepository.features.scans.ServerScansScreen
import uk.ac.ucl.holorepository.features.viewer.ServerScanViewerScreen
import uk.ac.ucl.holorepository.features.viewer.ViewerTarget
import uk.ac.ucl.holorepository.ui.components.selectTab
import kotlinx.serialization.Serializable
import uk.ac.ucl.holorepository.ui.components.ComingSoonScreen
import uk.ac.ucl.holorepository.ui.components.RoleTabs
import uk.ac.ucl.holorepository.ui.components.TabSpec

@Serializable private data object ScansTab
@Serializable private data object ScanQrTab
@Serializable private data object VideoMeetingTab
@Serializable private data object ReportsTab
@Serializable private data object SettingsTab

/** The doctor's tabs: Scans · Scan QR · Video Meeting · Reports · Settings (as iOS `DoctorTabView`). */
@Composable
fun DoctorTabs(links: LinksViewModel, settings: @Composable () -> Unit) {
    val navController = rememberNavController()
    val state by links.state.collectAsStateWithLifecycle()
    // A scan opened from Scan QR or a link shows in the Scans tab, so Back returns to the list (as iOS).
    LaunchedEffect(state.shown?.token) { if (state.shown != null) navController.selectTab(ScansTab) }
    RoleTabs(
        navController = navController,
        // The viewer uses the whole screen; Back returns to the list.
        showBottomBar = state.shown == null,
        tabs = listOf(
            TabSpec(ScansTab, "Scans", Icons.Outlined.ViewInAr) {
                val shown = state.shown
                var qrFor by remember { mutableStateOf<QrTarget?>(null) }
                qrFor?.let { ShowQrDialog(it, onDismiss = { qrFor = null }) }
                if (shown != null) ServerScanViewerScreen(
                    ViewerTarget(shown.recordId, shown.title, shown.serverAddress, shown.record, AppRole.Doctor),
                    token = shown.token,
                    onBack = links::closeShown,
                    onShowQr = { qrFor = QrTarget(shown.recordId, shown.title, shown.serverAddress) },
                )
                else ServerScansScreen(onOpen = links::show)
            },
            TabSpec(ScanQrTab, "Scan QR", Icons.Outlined.QrCodeScanner) {
                ScanQrScreen(AppRole.Doctor, opening = state.opening != null, onLink = links::openFromScanQr)
            },
            TabSpec(VideoMeetingTab, "Video Meeting", Icons.Outlined.Videocam) {
                ComingSoonScreen("Video Meeting", Icons.Outlined.Videocam,
                                 "Video meetings with patients and colleagues will be available here. This isn't ready yet.")
            },
            TabSpec(ReportsTab, "Reports", Icons.Outlined.Description) {
                ComingSoonScreen("Reports", Icons.Outlined.Description,
                                 "Clinical reports for your scans will be available here. This isn't ready yet.")
            },
            TabSpec(SettingsTab, "Settings", Icons.Outlined.Settings, settings),
        )
    )
}
