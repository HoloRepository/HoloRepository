package uk.ac.ucl.holorepository.core.model

/** A part of a group in the Structures list, e.g. "Vertebrae" in Bones: shown, hidden and faded together. */
data class StructurePart(
    /** "<group>/<name>", e.g. "bones/Vertebrae". */
    val id: String,
    val name: String,
    val structures: List<Structure>,
)

/**
 * How the Structures list arranges one group: its parts first, then the structures in no part (iOS
 * `StructureGroupList`). The parts follow the server's own viewer (`organSubgroups` in `src/server/src/holo/viewer.py`)
 * and the macOS app, by label name: the server's label table has no parts (its `parent` only links a lesion to its
 * organ).
 */
data class StructureGroupList(
    val group: StructureGroup,
    val parts: List<StructurePart>,
    val structures: List<Structure>,
) {
    /** Everything in the group, parts included. */
    val allStructures: List<Structure> get() = parts.flatMap { it.structures } + structures

    /**
     * What a search shows of the group: all of it when the group's name matches, else the parts and structures that
     * match (a part whole when its name matches). Null when nothing matches.
     */
    fun filtered(query: String): StructureGroupList? {
        val text = query.trim()
        if (text.isEmpty() || wordStarts(group.displayName, text)) return this
        val parts = parts.mapNotNull { part ->
            if (wordStarts(part.name, text)) part
            else part.structures.filter { wordStarts(it.name, text) }.takeIf { it.isNotEmpty() }?.let { part.copy(structures = it) }
        }
        val matching = structures.filter { wordStarts(it.name, text) }
        if (parts.isEmpty() && matching.isEmpty()) return null
        return StructureGroupList(group, parts, matching)
    }

    private class Rule(val name: String, pattern: String, val minimum: Int = 1, val spineOrder: Boolean = false) {
        val regex = Regex(pattern, RegexOption.IGNORE_CASE)
    }

    companion object {
        private val rules = mapOf(
            StructureGroup.Bones to listOf(
                Rule("Vertebrae", "vertebrae [ctls][0-9]+", spineOrder = true),
                Rule("Ribs", "(left|right) rib [0-9]+"),
            ),
            StructureGroup.Organs to listOf(
                Rule("Lung lobes", "(left|right) lung .+ lobe"),
                // The cardiac add-on's parts of the heart.
                Rule("Heart", "heart|myocardium|(left|right) (atrium|ventricle)", minimum = 2),
            ),
        )

        /** Arranges a group's structures (in the model's order) into its parts and the rest. */
        fun make(group: StructureGroup, structures: List<Structure>): StructureGroupList {
            var rest = structures
            val parts = mutableListOf<StructurePart>()
            for (rule in rules[group].orEmpty()) {
                val matching = rest.filter { rule.regex.matches(it.id) }
                if (matching.isEmpty() || matching.size < rule.minimum) continue
                val sorted = if (rule.spineOrder) matching.sortedWith(spineOrder) else matching.sortedWith(naturalOrder)
                val ids = sorted.map { it.id }.toSet()
                rest = rest.filter { it.id !in ids }
                parts += StructurePart("${group.name.lowercase()}/${rule.name}", rule.name, sorted)
            }
            return StructureGroupList(group, parts, rest)
        }

        /** Top to bottom: neck (C), chest (T), lower back (L), then sacral (S), each by number. */
        private val spineOrder = compareBy<Structure>({ level(it).first }, { level(it).second })

        private fun level(structure: Structure): Pair<Int, Int> {
            val code = structure.id.substringAfterLast(' ').uppercase()
            val region = "CTLS".indexOf(code.firstOrNull() ?: '?').let { if (it < 0) 4 else it }
            return region to (code.drop(1).toIntOrNull() ?: 0)
        }

        /** By name, with numbers in number order ("Left rib 9" before "Left rib 10"), as iOS. */
        private val naturalOrder = Comparator<Structure> { a, b -> naturalCompare(a.name, b.name) }

        internal fun naturalCompare(a: String, b: String): Int {
            val pattern = Regex("\\d+|\\D+")
            val left = pattern.findAll(a.lowercase()).map { it.value }.toList()
            val right = pattern.findAll(b.lowercase()).map { it.value }.toList()
            for (i in 0 until minOf(left.size, right.size)) {
                val x = left[i]
                val y = right[i]
                val result = if (x[0].isDigit() && y[0].isDigit()) {
                    x.toBigInteger().compareTo(y.toBigInteger())
                } else x.compareTo(y)
                if (result != 0) return result
            }
            return left.size - right.size
        }

        /**
         * Whether the text starts one of the name's words, as iOS and the macOS app search: "rib" finds "Left rib 3"
         * but not "Fibula"; "left lung" finds "Left lung upper lobe".
         */
        fun wordStarts(name: String, text: String): Boolean {
            val n = name.lowercase()
            val t = text.lowercase()
            if (t.isEmpty() || n.startsWith(t)) return true
            return n.indices.any { i -> i > 0 && !n[i - 1].isLetterOrDigit() && n.startsWith(t, i) }
        }
    }
}
