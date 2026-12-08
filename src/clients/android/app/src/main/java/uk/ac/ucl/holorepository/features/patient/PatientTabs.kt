package uk.ac.ucl.holorepository.features.patient

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.runtime.Composable
import kotlinx.serialization.Serializable
import uk.ac.ucl.holorepository.ui.components.ComingSoonScreen
import uk.ac.ucl.holorepository.ui.components.RoleTabs
import uk.ac.ucl.holorepository.ui.components.TabSpec

@Serializable private data object MyScansTab
@Serializable private data object ScanQrTab
@Serializable private data object ReportsTab
@Serializable private data object SettingsTab

/** The patient's tabs: My scans · Scan QR · Reports · Settings (as iOS `PatientTabView`). */
@Composable
fun PatientTabs(settings: @Composable () -> Unit) {
    RoleTabs(
        listOf(
            TabSpec(MyScansTab, "My scans", Icons.Outlined.ViewInAr) {
                // Arrives in android/2-qr-links.
                ComingSoonScreen("My scans", Icons.Outlined.ViewInAr,
                                 "Scans you open with your doctor's QR code will be kept here. This isn't ready yet.")
            },
            TabSpec(ScanQrTab, "Scan QR", Icons.Outlined.QrCodeScanner) {
                ComingSoonScreen("Scan QR", Icons.Outlined.QrCodeScanner,
                                 "Scanning the QR code your doctor shows you will be available here. This isn't ready yet.")
            },
            TabSpec(ReportsTab, "Reports", Icons.Outlined.Description) {
                ComingSoonScreen("Reports", Icons.Outlined.Description,
                                 "Easy-to-read reports about your scans will be shown here. This isn't ready yet.")
            },
            TabSpec(SettingsTab, "Settings", Icons.Outlined.Settings, settings),
        )
    )
}
