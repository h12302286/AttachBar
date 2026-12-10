import Testing
@testable import AttachBarCore

struct CompoundTests {
    // Small stand-in for the macOS dictionary
    let words: Set<String> = ["barriere", "frei", "freiheit", "freihandel", "arbeit", "vertrag", "vertragen", "entwurf",
                              "kunde", "workshop", "termin", "planung", "haus", "tür", "schlüssel", "der", "die"]
    var compound: Compound {
        Compound(isWord: { words.contains($0.lowercased()) },
                 complete: { p in words.filter { $0.hasPrefix(p.lowercased()) && $0.count > p.count }.sorted { $0.count < $1.count } })
    }

    @Test func splitsKnownParts() {
        #expect(compound.isCompound("Barrierefreiheit"))
        #expect(compound.isCompound("Arbeitsvertragsentwurf"))   // linking "s" twice
        #expect(compound.isCompound("Haustürschlüssel"))
        #expect(compound.isCompound("Kundenworkshop"))            // linking "n"
        #expect(!compound.isCompound("Barrierefreiheitx"))
        #expect(!compound.isCompound("Hausxyzschlüssel"))
        #expect(!compound.isCompound("Haus"))                      // a single word is not a compound
    }

    @Test func completesTheLastPart() {
        #expect(compound.endings("Barrierefreih").first == "eit")
        #expect(compound.endings("Arbeitsvertr").first == "ag")
        #expect(compound.endings("Terminplan").first == "ung")
        #expect(compound.endings("Xyzabcfreih").isEmpty)           // unknown front: no guess
        #expect(compound.endings("Hau").isEmpty)                    // too short
    }
}
