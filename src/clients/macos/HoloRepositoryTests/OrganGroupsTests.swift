import Foundation
import Testing
@testable import HoloRepository

/// The organ list's groups, in the server viewer's order, and searching it.
@MainActor
struct OrganGroupsTests {
    private var nextID = 0

    private mutating func organ(_ name: String, _ tissue: String) -> Organ {
        nextID += 1
        return Organ(["id": nextID, "name": name, "tissue": tissue])!
    }

    private func names(_ group: OrganGroup?) -> [String] { group?.organs.map(\.name) ?? [] }

    @Test mutating func organsAreGroupedByTissueInTheServerViewersOrder() {
        let organs = [organ("Brain", "brain"), organ("Spleen", "spleen"), organ("Aorta", "artery"),
                      organ("Femur left", "bone"), organ("Gluteus maximus left", "muscle"), organ("Thing", "other"),
                      organ("Inferior vena cava", "vein"), organ("Spinal cord", "nerve")]
        let groups = OrganGroup.grouping(organs)
        #expect(groups.map(\.name) == ["Internal Organs", "Blood Vessels", "Bones", "Muscles", "Nervous System", "Other Structures"])
        #expect(Set(names(groups[1])) == ["Aorta", "Inferior vena cava"])
        #expect(Set(names(groups[4])) == ["Brain", "Spinal cord"])
    }

    @Test mutating func emptyGroupsAreLeftOut() {
        let groups = OrganGroup.grouping([organ("Liver", "liver"), organ("Sacrum", "bone")])
        #expect(groups.map(\.name) == ["Internal Organs", "Bones"])
    }

    @Test mutating func vertebraeGoFromTheNeckDown() {
        let organs = ["vertebrae S1", "vertebrae L2", "vertebrae T10", "vertebrae C7", "vertebrae T2", "vertebrae C1"]
            .map { organ($0, "bone") } + [organ("Sacrum", "bone")]
        let bones = OrganGroup.grouping(organs)[0]
        let vertebrae = bones.subgroups.first { $0.name == "Vertebrae" }
        #expect(names(vertebrae) == ["vertebrae C1", "vertebrae C7", "vertebrae T2", "vertebrae T10", "vertebrae L2", "vertebrae S1"])
        #expect(vertebrae?.id == "Bones/Vertebrae")
        #expect(names(bones) == ["Sacrum"]) // not a vertebra: stays in Bones itself
    }

    @Test mutating func ribsAreInNumberOrder() {
        let organs = ["left rib 10", "left rib 2", "right rib 1", "left rib 1"].map { organ($0, "bone") }
        let ribs = OrganGroup.grouping(organs)[0].subgroups.first { $0.name == "Ribs" }
        #expect(names(ribs) == ["left rib 1", "left rib 2", "left rib 10", "right rib 1"])
    }

    @Test mutating func lungLobesAreAPartOfInternalOrgans() {
        let organs = [organ("left lung upper lobe", "lung"), organ("right lung middle lobe", "lung"), organ("Trachea", "trachea")]
        let organsGroup = OrganGroup.grouping(organs)[0]
        #expect(organsGroup.subgroups.map(\.name) == ["Lung Lobes"])
        #expect(organsGroup.subgroups[0].organs.count == 2)
        #expect(names(organsGroup) == ["Trachea"])
        #expect(organsGroup.allOrgans.count == 3)
    }

    @Test mutating func anOrgansGroupsAreFoundOutermostFirst() {
        let rib = organ("right rib 4", "bone")
        let groups = OrganGroup.grouping([rib, organ("Liver", "liver")])
        #expect(OrganGroup.path(to: rib.id, in: groups) == ["Bones", "Bones/Ribs"])
        #expect(OrganGroup.path(to: 999, in: groups).isEmpty)
    }

    // MARK: - Search

    @Test func searchFindsTheStartsOfWords() {
        #expect(OrganGroup.wordStarts(in: "Left rib 3", with: "rib"))
        #expect(OrganGroup.wordStarts(in: "Left rib 3", with: "left rib"))
        #expect(OrganGroup.wordStarts(in: "Left rib 3", with: "RIB"))
        #expect(OrganGroup.wordStarts(in: "vertebrae T10", with: "t1"))
        #expect(!OrganGroup.wordStarts(in: "Fibula", with: "rib"))
    }

    @Test mutating func searchShowsAWholeGroupWhenItsNameMatches() throws {
        let groups = OrganGroup.grouping([organ("left rib 1", "bone"), organ("Sacrum", "bone"), organ("Liver", "liver")])
        let bones = try #require(groups.first { $0.name == "Bones" })
        #expect(bones.filtered(by: "bones")?.allOrgans.count == 2)
        #expect(bones.filtered(by: "")?.allOrgans.count == 2)
    }

    @Test mutating func searchShowsOnlyMatchingOrgansAndParts() throws {
        let groups = OrganGroup.grouping([organ("left rib 1", "bone"), organ("right rib 2", "bone"), organ("Sacrum", "bone")])
        let bones = try #require(groups.first)
        let found = try #require(bones.filtered(by: "left"))
        #expect(found.allOrgans.map(\.name) == ["left rib 1"])
        #expect(found.subgroups.map(\.name) == ["Ribs"])
        #expect(bones.filtered(by: "liver") == nil)
    }
}
