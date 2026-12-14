package uk.ac.ucl.holorepository.core.viewer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ViewerFilesTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun cacheNamesAreSafe() {
        assertTrue(ViewerFiles.isSafeName("10_0_2_2-8000-abc-123.mz3"))
        assertTrue(ViewerFiles.isSafeName("rec-organ-5.mz3"))
    }

    @Test fun pathsOutsideTheCacheAreRefused() {
        assertFalse(ViewerFiles.isSafeName(""))
        assertFalse(ViewerFiles.isSafeName("../secret"))
        assertFalse(ViewerFiles.isSafeName("a/b.mz3"))
        assertFalse(ViewerFiles.isSafeName(".hidden"))
        assertFalse(ViewerFiles.isSafeName("é.mz3"))
        assertFalse(ViewerFiles.isSafeName("a%2Fb"))
    }

    @Test fun servesOnlyFilesThatExist() {
        folder.newFile("scan.nii").writeText("x")
        assertEquals("scan.nii", ViewerFiles.serverFile(folder.root, "scan.nii")?.name)
        assertNull(ViewerFiles.serverFile(folder.root, "missing.nii"))
        folder.newFolder("dir")
        assertNull(ViewerFiles.serverFile(folder.root, "dir"))
    }

    @Test fun gzipIsServedAsBytes() {
        assertEquals("application/gzip", ViewerFiles.mimeType("scan.nii.gz"))
        assertEquals("application/octet-stream", ViewerFiles.mimeType("mesh.mz3"))
        assertEquals("application/octet-stream", ViewerFiles.mimeType("scan.nii"))
        assertEquals("text/javascript", ViewerFiles.mimeType("holo_viewer.js"))
    }
}
