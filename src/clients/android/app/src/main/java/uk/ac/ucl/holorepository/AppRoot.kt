package uk.ac.ucl.holorepository

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.features.doctor.DoctorTabs
import uk.ac.ucl.holorepository.features.patient.PatientTabs
import uk.ac.ucl.holorepository.features.role.RoleChoiceScreen
import uk.ac.ucl.holorepository.features.settings.SettingsScreen
import uk.ac.ucl.holorepository.ui.components.ComingSoonScreen
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ViewInAr

/** Shows the role picker until a role is chosen, then that role's tabs, in its accent (as iOS `RootView`). */
@Composable
fun AppRoot(appViewModel: AppViewModel = viewModel(factory = AppViewModel.Factory)) {
    val state by appViewModel.role.collectAsStateWithLifecycle()
    val role = (state as? RoleState.Ready)?.role
    HoloRepositoryTheme(role = role) {
        when (state) {
            RoleState.Loading -> Box(Modifier.fillMaxSize().background(HoloTheme.colors.background))
            is RoleState.Ready -> when (role) {
                null -> RoleChoiceScreen(onChoose = appViewModel::setRole)
                AppRole.Doctor -> DoctorTabs(
                    scans = {
                        ComingSoonScreen("Scans", Icons.Outlined.ViewInAr,
                                         "The server's scans will be listed here. This isn't ready yet.")
                    },
                    settings = { Settings(role, appViewModel) },
                )
                AppRole.Patient -> PatientTabs(settings = { Settings(role, appViewModel) })
            }
        }
    }
}

@Composable
private fun Settings(role: AppRole, appViewModel: AppViewModel) {
    SettingsScreen(role = role, appVersion = BuildConfig.VERSION_NAME, onSwitchView = { appViewModel.setRole(null) })
}
