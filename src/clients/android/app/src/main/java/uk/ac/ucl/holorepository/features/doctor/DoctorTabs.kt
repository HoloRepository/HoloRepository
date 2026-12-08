package uk.ac.ucl.holorepository.features.doctor

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.runtime.Composable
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
fun DoctorTabs(scans: @Composable () -> Unit, settings: @Composable () -> Unit) {
    RoleTabs(
        listOf(
            TabSpec(ScansTab, "Scans", Icons.Outlined.ViewInAr, scans),
            TabSpec(ScanQrTab, "Scan QR", Icons.Outlined.QrCodeScanner) {
                // Arrives in android/2-qr-links.
                ComingSoonScreen("Scan QR", Icons.Outlined.QrCodeScanner,
                                 "Scanning a scan's QR code or pasting its link will be available here. This isn't ready yet.")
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
