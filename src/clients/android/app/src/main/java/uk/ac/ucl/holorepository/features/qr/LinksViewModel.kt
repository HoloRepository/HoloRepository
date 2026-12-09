package uk.ac.ucl.holorepository.features.qr

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.data.LinkOpener
import uk.ac.ucl.holorepository.core.data.OpenedScansStore
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.OpenedScan
import uk.ac.ucl.holorepository.core.model.ScanLink

/**
 * The one place that opens scan links, for the whole app (as iOS `AppState.pendingLink`, `ScanLinkResolver` and
 * `opensPendingScanLinks`). Links from outside the app wait here while the role picker shows, and open once a role
 * is chosen. A newer link replaces one that is still opening.
 *
 * - Doctor: the record is found on its server, then shown in the Scans tab.
 * - Patient: the record is found, saved in My scans, then shown there.
 */
class LinksViewModel(
    role: Flow<AppRole?>,
    private val savedAddress: Flow<String>,
    private val opener: LinkOpener,
    private val openedScans: OpenedScansStore,
) : ViewModel() {
    enum class Source { OutsideApp, ScanQr }

    data class LinkError(val title: String, val message: String)

    /** A scan to show in a role's tabs, until the viewer arrives. `token` tells repeated opens apart. */
    data class Shown(
        val recordId: String,
        val title: String,
        val serverAddress: String,
        /** The server's record, when it came from the server just now (null for a saved patient scan). */
        val record: ApiRecord?,
        val token: Long,
    )

    data class UiState(
        /** Set while a link's record is being looked for. */
        val opening: Source? = null,
        val error: LinkError? = null,
        val shown: Shown? = null,
    )

    private data class Pending(val link: ScanLink, val source: Source)
    private object Unset

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()
    private val pending = MutableStateFlow<Pending?>(null)
    private var nextToken = 0L

    init {
        viewModelScope.launch {
            // One collector for both, so a role change is always seen before a link opens for it (with two, a
            // slow first role could arrive after a link opened at start and close it again).
            var lastRole: Any? = Unset
            combine(role.distinctUntilChanged(), pending) { role, pending -> role to pending }
                .collectLatest { (role, pending) ->
                    // A scan shown for one role isn't shown after switching view.
                    if (role != lastRole) {
                        lastRole = role
                        _state.update { it.copy(shown = null) }
                    }
                    if (role != null && pending != null) open(role, pending)
                }
        }
    }

    /** A holorepository:// link opened from outside the app (`MainActivity`). */
    fun openFromOutside(text: String) {
        val link = ScanLink.parse(text)
        if (link == null) {
            _state.update {
                it.copy(error = LinkError("Can't open this link",
                    "This link isn't a HoloRepository scan link, so it can't be opened. Ask for a new QR code or link."))
            }
            return
        }
        _state.update { it.copy(error = null) }
        pending.value = Pending(link, Source.OutsideApp)
    }

    /** A link read by the Scan QR tab (camera or paste). Ignored while another is opening. */
    fun openFromScanQr(link: ScanLink) {
        if (_state.value.opening != null) return
        pending.value = Pending(link, Source.ScanQr)
    }

    /** A doctor's scan from the server list. */
    fun show(record: ApiRecord, serverAddress: String) = show(record.id, record.title, serverAddress, record)

    /** A patient's saved scan. */
    fun show(scan: OpenedScan) = show(scan.recordId, scan.title, scan.serverAddress, null)

    fun closeShown() = _state.update { it.copy(shown = null) }

    fun dismissError() = _state.update { it.copy(error = null) }

    private fun show(id: String, title: String, server: String, record: ApiRecord?) =
        _state.update { it.copy(shown = Shown(id, title, server, record, ++nextToken)) }

    private suspend fun open(role: AppRole, pending: Pending) {
        _state.update { it.copy(opening = pending.source) }
        try {
            val result = opener.resolve(pending.link, savedAddress.first())
            // Saved before anything else changes, so leaving here can't lose it.
            val saved = if (result is LinkOpener.Result.Found && role == AppRole.Patient) {
                openedScans.add(result.record, result.serverAddress)
            } else null
            this.pending.value = null
            when (result) {
                is LinkOpener.Result.Found ->
                    if (saved != null) show(saved) else show(result.record, result.serverAddress)
                is LinkOpener.Result.Failed -> _state.update {
                    // As iOS: "Can't open this scan" in Scan QR, "Can't open this link" for links from outside.
                    val title = if (pending.source == Source.ScanQr) "Can't open this scan" else "Can't open this link"
                    it.copy(error = LinkError(title, result.message))
                }
            }
        } finally {
            _state.update { it.copy(opening = null) }
        }
    }

    companion object {
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer {
                val container = application().container
                LinksViewModel(container.settings.role, container.server.address, container.linkOpener,
                               container.openedScans)
            }
        }
    }
}
