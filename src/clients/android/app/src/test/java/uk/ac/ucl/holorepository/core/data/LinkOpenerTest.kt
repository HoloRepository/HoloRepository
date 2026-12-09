package uk.ac.ucl.holorepository.core.data

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Test
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloJson
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.model.ScanLink

/** Uses the real `GET /records` response in records.json. */
class LinkOpenerTest {
    private val records: List<ApiRecord> = HoloJson.decodeFromString(
        ListSerializer(ApiRecord.serializer()),
        checkNotNull(javaClass.classLoader?.getResource("records.json")).readText(),
    )
    private val id = records.single().id
    private val asked = mutableListOf<String>()
    private val opener = LinkOpener { address -> asked += address; records }

    @Test fun usesTheLinksServer() = runBlocking {
        val result = opener.resolve(ScanLink(id, "http://192.168.1.20:8000"), savedAddress = "http://10.0.2.2:8000")
        assertEquals(LinkOpener.Result.Found(records.single(), "http://192.168.1.20:8000"), result)
        assertEquals(listOf("http://192.168.1.20:8000"), asked)
    }

    @Test fun usesTheSavedServerWhenTheLinkHasNone() = runBlocking {
        val result = opener.resolve(ScanLink(id, null), savedAddress = "http://10.0.2.2:8000")
        assertEquals(LinkOpener.Result.Found(records.single(), "http://10.0.2.2:8000"), result)
    }

    @Test fun recordNotOnTheServer() = runBlocking {
        val result = opener.resolve(ScanLink("missing", "http://10.0.2.2:8000"), "http://10.0.2.2:8000")
        assertEquals(LinkOpener.Result.Failed("The server at http://10.0.2.2:8000 doesn't have this scan. It may have been deleted, or the code may be for a different server."), result)
    }

    @Test fun serverErrorsNameTheServer() = runBlocking {
        val failing = LinkOpener { throw HoloServerError.Unreachable() }
        val result = failing.resolve(ScanLink(id, null), "http://10.0.2.2:8001")
        assertEquals(LinkOpener.Result.Failed("Can't reach the HoloRepository server. Check it's running and that this phone is on the same network.\n\nServer: http://10.0.2.2:8001"), result)
    }

    @Test fun invalidSavedAddress() = runBlocking {
        val result = opener.resolve(ScanLink(id, null), savedAddress = "ftp://x")
        assertEquals(LinkOpener.Result.Failed("The server address isn't valid. It should look like http://192.168.1.20:8000."), result)
        assertEquals(emptyList<String>(), asked)
    }
}
