package uk.ac.ucl.holorepository.features.scans

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material.icons.outlined.QrCode
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.SearchOff
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.features.scans.ServerScansViewModel.Content
import uk.ac.ucl.holorepository.features.scans.ServerScansViewModel.UiState
import uk.ac.ucl.holorepository.features.qr.QrTarget
import uk.ac.ucl.holorepository.features.qr.ShowQrDialog
import uk.ac.ucl.holorepository.features.settings.ServerAddressDialog
import uk.ac.ucl.holorepository.features.settings.ServerSettingsViewModel
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** The doctor's Scans tab: the server's scans, newest first (as iOS `ServerScansView`). */
@Composable
fun ServerScansScreen(
    /** Opens a scan, with the address of the server it's on. */
    onOpen: (ApiRecord, String) -> Unit,
    viewModel: ServerScansViewModel = viewModel(factory = ServerScansViewModel.Factory),
    serverSettings: ServerSettingsViewModel = viewModel(factory = ServerSettingsViewModel.Factory),
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    var editingAddress by rememberSaveable { mutableStateOf(false) }
    var qrFor by remember { mutableStateOf<QrTarget?>(null) }
    var renaming by remember { mutableStateOf<ApiRecord?>(null) }
    var deleting by remember { mutableStateOf<ApiRecord?>(null) }
    qrFor?.let { ShowQrDialog(it, onDismiss = { qrFor = null }) }
    renaming?.let { record ->
        RenameScanDialog(record.name, onRename = { viewModel.rename(record, it) }, onDismiss = { renaming = null })
    }
    deleting?.let { record ->
        DeleteScanDialog(record, onDelete = { viewModel.delete(record) }, onDismiss = { deleting = null })
    }
    state.failure?.let { (title, message) ->
        ScanActionFailedDialog(title, message, onDismiss = viewModel::dismissFailure)
    }
    // Checks the server every 30 s while the tab is showing (stops in the background and when another tab shows).
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle, state.address) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                delay(ServerScansViewModel.CHECK_INTERVAL_MS)
                viewModel.check()
            }
        }
    }
    if (editingAddress) {
        ServerAddressDialog(current = state.address, onSave = serverSettings::save, onDismiss = { editingAddress = false })
    }
    ServerScansContent(
        state = state,
        snackbar = snackbar,
        onQuery = viewModel::setQuery,
        onRefresh = viewModel::refresh,
        onChangeAddress = { editingAddress = true },
        onOpen = { onOpen(it, state.address) },
        onShowQr = { qrFor = QrTarget(it.id, it.title, state.address) },
        onRename = { renaming = it },
        onDelete = { deleting = it },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ServerScansContent(
    state: UiState,
    snackbar: SnackbarHostState,
    onQuery: (String) -> Unit,
    onRefresh: () -> Unit,
    onChangeAddress: () -> Unit,
    onOpen: (ApiRecord) -> Unit,
    onShowQr: (ApiRecord) -> Unit,
    onRename: (ApiRecord) -> Unit = {},
    onDelete: (ApiRecord) -> Unit = {},
) {
    HoloScreen(title = "Scans", snackbarHostState = snackbar) { padding ->
        val modifier = Modifier.fillMaxSize().padding(padding)
        when (val content = state.content) {
            Content.Loading -> Column(
                modifier, horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Spacing.s, Alignment.CenterVertically),
            ) {
                CircularProgressIndicator()
                Text("Checking the server…", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            is Content.Failed -> MessageState(
                icon = Icons.Outlined.WifiOff,
                title = "Can't reach the server",
                message = "${content.message}\n\nServer: ${state.address}",
                modifier = modifier,
                actionLabel = "Try again", onAction = onRefresh,
                secondaryLabel = "Change server address", onSecondary = onChangeAddress,
            )

            is Content.Loaded -> PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = onRefresh,
                                                  modifier = modifier) {
                if (content.records.isEmpty()) {
                    Column(Modifier.verticalScroll(rememberScrollState()).padding(Spacing.m)) {
                        ServerStatusRow(state.status, state.address, onClick = onChangeAddress)
                        MessageState(
                            icon = Icons.Outlined.Inbox,
                            title = "No scans on the server yet",
                            message = "Upload a CT on the server's own page (${state.address}). When it has finished, pull down to refresh.",
                            actionLabel = "Refresh", onAction = onRefresh,
                        )
                    }
                } else {
                    ScanList(state, content.records, onQuery, onOpen, onShowQr, onRename, onDelete, onChangeAddress)
                }
            }
        }
    }
}

@Composable
private fun ScanList(
    state: UiState,
    records: List<ApiRecord>,
    onQuery: (String) -> Unit,
    onOpen: (ApiRecord) -> Unit,
    onShowQr: (ApiRecord) -> Unit,
    onRename: (ApiRecord) -> Unit,
    onDelete: (ApiRecord) -> Unit,
    onChangeAddress: () -> Unit,
) {
    val shown = state.shown.orEmpty()
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(Spacing.m),
        verticalArrangement = Arrangement.spacedBy(Spacing.s),
    ) {
        item { SearchField(state.query, onQuery) }
        item { ServerStatusRow(state.status, state.address, onClick = onChangeAddress) }
        if (shown.isEmpty()) {
            item {
                MessageState(
                    icon = Icons.Outlined.SearchOff,
                    title = "No results for \"${state.query.trim()}\"",
                    message = "Check the spelling or try a new search.",
                    modifier = Modifier.heightIn(min = 240.dp),
                )
            }
        } else {
            item {
                val shape = RoundedCornerShape(Radius.card)
                Column(
                    Modifier.clip(shape).background(HoloTheme.colors.card, shape)
                        .border(1.dp, HoloTheme.colors.cardBorder, shape)
                ) {
                    shown.forEachIndexed { index, record ->
                        if (index > 0) HorizontalDivider(color = HoloTheme.colors.cardBorder)
                        ScanRow(record, isNewest = record.id == records.first().id, isBusy = record.id in state.busyIds,
                                onOpen = onOpen, onShowQr = onShowQr, onRename = onRename, onDelete = onDelete)
                    }
                }
            }
        }
        item {
            Text(
                "${records.size} ${if (records.size == 1) "scan" else "scans"}, newest first. Use a scan's menu to rename or delete it.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = Spacing.m),
            )
        }
    }
}

@Composable
private fun SearchField(query: String, onQuery: (String) -> Unit) {
    OutlinedTextField(
        value = query,
        onValueChange = onQuery,
        modifier = Modifier.fillMaxWidth(),
        placeholder = { Text("Search name or scan ID") },
        leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQuery("") }) { Icon(Icons.Outlined.Close, contentDescription = "Clear search") }
            }
        },
        singleLine = true,
        shape = RoundedCornerShape(Radius.button),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        colors = OutlinedTextFieldDefaults.colors(
            unfocusedContainerColor = HoloTheme.colors.card, focusedContainerColor = HoloTheme.colors.card,
            unfocusedBorderColor = HoloTheme.colors.cardBorder,
        ),
    )
}

/** One scan: its name (or "Scan 1a2b3c4d") and "Newest · Ready to view". Opens only with a 3D model. Its menu
 *  renames or deletes it on the server. */
@Composable
private fun ScanRow(
    record: ApiRecord,
    isNewest: Boolean,
    isBusy: Boolean,
    onOpen: (ApiRecord) -> Unit,
    onShowQr: (ApiRecord) -> Unit,
    onRename: (ApiRecord) -> Unit,
    onDelete: (ApiRecord) -> Unit,
) {
    val canOpen = record.texturedMesh != null && !isBusy
    var menuOpen by remember { mutableStateOf(false) }
    val detail = ServerScansViewModel.detail(record, isNewest)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .let { if (canOpen) it.clickable(onClickLabel = "Open the scan in the viewer") { onOpen(record) } else it }
            .semantics(mergeDescendants = true) { contentDescription = "${record.title}. $detail" }
            .padding(horizontal = Spacing.m, vertical = Spacing.s)
            .heightIn(min = MinTouchTarget),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
            Text(record.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (isBusy) {
            CircularProgressIndicator(Modifier.padding(Spacing.s).size(20.dp).semantics { contentDescription = "Updating on the server" },
                                      strokeWidth = 2.dp)
        }
        IconButton(onClick = { onShowQr(record) }) {
            Icon(Icons.Outlined.QrCode, contentDescription = "Show QR to patient for ${record.title}",
                 tint = MaterialTheme.colorScheme.primary)
        }
        Box {
            IconButton(onClick = { menuOpen = true }, enabled = !isBusy) {
                Icon(Icons.Outlined.MoreVert, contentDescription = "More for ${record.title}")
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                DropdownMenuItem(
                    text = { Text("Rename…") },
                    leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                    onClick = { menuOpen = false; onRename(record) },
                )
                DropdownMenuItem(
                    text = { Text("Delete from Server…", color = HoloTheme.colors.danger) },
                    leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null, tint = HoloTheme.colors.danger) },
                    onClick = { menuOpen = false; onDelete(record) },
                )
            }
        }
        if (canOpen) {
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
                 tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@PreviewLightDark
@Composable
private fun ServerScansErrorPreview() {
    HoloRepositoryTheme {
        ServerScansContent(
            state = UiState(address = "http://10.0.2.2:8000",
                            content = Content.Failed("Can't reach the HoloRepository server. Check it's running and that this phone is on the same network.")),
            snackbar = remember { SnackbarHostState() }, onQuery = {}, onRefresh = {}, onChangeAddress = {}, onOpen = {}, onShowQr = {},
        )
    }
}
