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
import uk.ac.ucl.holorepository.features.qr.LinkDialogs
import uk.ac.ucl.holorepository.features.qr.LinksViewModel
import uk.ac.ucl.holorepository.features.settings.ServerSettingsSection
import uk.ac.ucl.holorepository.features.settings.StorageSettingsSection
import uk.ac.ucl.holorepository.features.settings.SettingsScreen
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme

/** Shows the role picker until a role is chosen, then that role's tabs, in its accent (as iOS `RootView`). */
@Composable
fun AppRoot(
    appViewModel: AppViewModel = viewModel(factory = AppViewModel.Factory),
    links: LinksViewModel = viewModel(factory = LinksViewModel.Factory),
) {
    val state by appViewModel.role.collectAsStateWithLifecycle()
    val linkState by links.state.collectAsStateWithLifecycle()
    val role = (state as? RoleState.Ready)?.role
    HoloRepositoryTheme(role = role) {
        when (state) {
            RoleState.Loading -> Box(Modifier.fillMaxSize().background(HoloTheme.colors.background))
            is RoleState.Ready -> when (role) {
                null -> RoleChoiceScreen(onChoose = appViewModel::setRole)
                AppRole.Doctor -> DoctorTabs(links, settings = { Settings(role, appViewModel) })
                AppRole.Patient -> PatientTabs(links, settings = { Settings(role, appViewModel) })
            }
        }
        LinkDialogs(linkState, onDismissError = links::dismissError)
    }
}

@Composable
private fun Settings(role: AppRole, appViewModel: AppViewModel) {
    SettingsScreen(
        role = role,
        appVersion = BuildConfig.VERSION_NAME,
        onSwitchView = { appViewModel.setRole(null) },
        serverSection = { ServerSettingsSection() },
        storageSection = { StorageSettingsSection() },
    )
}
