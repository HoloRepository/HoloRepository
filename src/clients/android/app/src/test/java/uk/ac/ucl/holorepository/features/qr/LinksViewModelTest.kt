package uk.ac.ucl.holorepository.features.qr

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.builtins.ListSerializer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloJson
import uk.ac.ucl.holorepository.core.data.LinkOpener
import uk.ac.ucl.holorepository.core.data.OpenedScansStore
import uk.ac.ucl.holorepository.core.model.AppRole

@OptIn(ExperimentalCoroutinesApi::class)
class LinksViewModelTest {
    @get:Rule val folder = TemporaryFolder()

    private val records: List<ApiRecord> = HoloJson.decodeFromString(
        ListSerializer(ApiRecord.serializer()),
        checkNotNull(javaClass.classLoader?.getResource("records.json")).readText(),
    )
    private val id = records.single().id
    private val link = "holorepository://record/$id?server=http://192.168.1.20:8000"
    private val role = MutableStateFlow<AppRole?>(null)
    private lateinit var store: OpenedScansStore
    private lateinit var links: LinksViewModel

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        store = OpenedScansStore(File(folder.root, "opened.json"), Dispatchers.Unconfined)
        links = LinksViewModel(role, flowOf("http://10.0.2.2:8000"), LinkOpener { records }, store)
    }

    @After fun tearDown() = Dispatchers.resetMain()

    @Test fun waitsForARoleThenOpens() = runTest {
        links.openFromOutside(link)
        assertNull(links.state.value.shown)
        role.value = AppRole.Doctor
        val shown = links.state.value.shown
        assertEquals(id, shown?.recordId)
        assertEquals("http://192.168.1.20:8000", shown?.serverAddress)
        assertEquals(emptyList<Any>(), store.scans.first())
    }

    @Test fun patientScansAreSaved() = runTest {
        role.value = AppRole.Patient
        links.openFromOutside(link)
        assertEquals(id, links.state.value.shown?.recordId)
        assertEquals(listOf(id), store.scans.first().map { it.recordId })
        assertEquals("http://192.168.1.20:8000", store.scans.first().single().serverAddress)
    }

    @Test fun invalidLinkFromOutside() = runTest {
        links.openFromOutside("holorepository://nothing")
        assertEquals("Can't open this link", links.state.value.error?.title)
        links.dismissError()
        assertNull(links.state.value.error)
    }

    @Test fun missingRecordFromScanQr() = runTest {
        role.value = AppRole.Patient
        links.openFromScanQr(uk.ac.ucl.holorepository.core.model.ScanLink("missing", null))
        assertEquals("Can't open this scan", links.state.value.error?.title)
        assertNull(links.state.value.shown)
        assertEquals(emptyList<Any>(), store.scans.first())
    }

    @Test fun switchingViewClosesTheScan() = runTest {
        role.value = AppRole.Doctor
        links.openFromOutside(link)
        role.value = null
        assertNull(links.state.value.shown)
    }
}
