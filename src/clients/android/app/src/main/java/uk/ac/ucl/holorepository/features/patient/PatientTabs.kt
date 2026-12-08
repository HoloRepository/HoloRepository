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
import uk.ac.ucl.holorepository.ui.components.selectTab
import androidx.navigation.compose.rememberNavController

@Serializable private data object MyScansTab
@Serializable private data object ScanQrTab
@Serializable private data object ReportsTab
@Serializable private data object SettingsTab

/** The patient's tabs: My scans · Scan QR · Reports · Settings (as iOS `PatientTabView`). */
@Composable
fun PatientTabs(settings: @Composable () -> Unit) {
    val navController = rememberNavController()
    RoleTabs(
        navController = navController,
        tabs = listOf(
            TabSpec(MyScansTab, "My scans", Icons.Outlined.ViewInAr) {
                // Nothing to open yet: links and QR codes add scans from the next commit on.
                MyScansScreen(onOpen = {}, onScanQr = { navController.selectTab(ScanQrTab) })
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
