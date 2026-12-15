package uk.ac.ucl.holorepository.core.model

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Parts and search, on the label names of the real job's label table (label-table.json). */
class StructureListTest {
    private val names: List<String> = Json.parseToJsonElement(
        checkNotNull(javaClass.classLoader?.getResource("label-table.json")).readText()
    ).jsonObject.entries.sortedBy { it.key.toInt() }.map { (it.value as JsonObject)["name"]!!.jsonPrimitive.content }

    private fun group(name: String) = when {
        "rib" in name || "vertebrae" in name || "cartilage" in name -> StructureGroup.Bones
        else -> StructureGroup.Organs
    }

    private val structures = names.map { Structure(it, it.replaceFirstChar(Char::uppercase), group = group(it), colorHex = "#000000") }
    private val bones = StructureGroupList.make(StructureGroup.Bones, structures.filter { it.group == StructureGroup.Bones })
    private val organs = StructureGroupList.make(StructureGroup.Organs, structures.filter { it.group == StructureGroup.Organs })

    @Test fun partsByNameAsTheServersViewer() {
        assertEquals(listOf("Vertebrae", "Ribs"), bones.parts.map { it.name })
        // Top to bottom, not by label.
        assertEquals(listOf("vertebrae T11", "vertebrae T12", "vertebrae L1", "vertebrae L2"), bones.parts[0].structures.map { it.id })
        // Numbers in number order.
        assertEquals(listOf("left rib 7", "left rib 8", "left rib 9", "left rib 10"), bones.parts[1].structures.take(4).map { it.id })
        assertEquals(12, bones.parts[1].structures.size)
        assertEquals(listOf("costal cartilages"), bones.structures.map { it.id })
        assertEquals(listOf("Lung lobes"), organs.parts.map { it.name })
        assertEquals(4, organs.parts.single().structures.size)
        assertEquals(bones.allStructures.size, structures.count { it.group == StructureGroup.Bones })
    }

    @Test fun searchByTheStartOfAnyWord() {
        assertEquals(listOf("Ribs" to 12), bones.filtered("rib")!!.parts.map { it.name to it.structures.size })
        assertEquals(listOf("Ribs" to 6), bones.filtered("left rib")!!.parts.map { it.name to it.structures.size })
        assertEquals(listOf("Vertebrae" to 2), bones.filtered("T1")!!.parts.map { it.name to it.structures.size })
        assertEquals(bones, bones.filtered("bones"))
        assertEquals(listOf("costal cartilages"), bones.filtered("cart")!!.structures.map { it.id })
        assertNull(bones.filtered("fibula"))
        assertTrue(StructureGroupList.wordStarts("Left lung upper lobe", "lung up"))
        assertFalse(StructureGroupList.wordStarts("Fibula", "ib"))
    }

    @Test fun naturalOrder() {
        assertTrue(StructureGroupList.naturalCompare("Left rib 9", "Left rib 10") < 0)
        assertTrue(StructureGroupList.naturalCompare("Left rib 10", "Right rib 1") < 0)
    }
}
