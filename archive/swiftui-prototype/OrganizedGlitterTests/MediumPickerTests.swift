import Testing

@testable import OrganizedGlitter

struct MediumPickerTests {
  private let entries = MediumPickerLogic.sorted([
    ManagedListEntry(id: "gel", name: "Gelly Roll", type: "gel_pen", brand: "Sakura"),
    ManagedListEntry(id: "ohuhu", name: "Ohuhu 320", type: "alcohol_marker"),
    ManagedListEntry(id: "prisma", name: "Prismacolor", type: "colored_pencil"),
    ManagedListEntry(id: "poly", name: "Polychromos", type: "colored_pencil"),
    ManagedListEntry(id: "new", name: "Mystery", type: "not_known_yet"),
  ])

  @Test func suggestionsLeadWithChosenThenMostUsedAndKeepTheirPlace() {
    var shown: [String] = []
    let first = MediumPickerLogic.suggestions(
      shown: &shown, selection: ["prisma"], usage: ["ohuhu": 4, "gel": 9], sorted: entries)
    #expect(first.map(\.id) == ["prisma", "gel", "ohuhu", "new", "poly"])

    let afterUntick = MediumPickerLogic.suggestions(
      shown: &shown, selection: [], usage: ["ohuhu": 4, "gel": 9], sorted: entries)
    #expect(afterUntick.map(\.id) == first.map(\.id))
  }

  @Test func suggestionsStopAtFiveUnchosen() {
    var shown: [String] = []
    let many = (1...8).map { ManagedListEntry(id: "m\($0)", name: "Medium \($0)") }
    let result = MediumPickerLogic.suggestions(shown: &shown, selection: [], usage: [:], sorted: many)
    #expect(result.map(\.id) == ["m1", "m2", "m3", "m4", "m5"])
  }

  @Test func searchMatchesNameOrBrand() {
    #expect(MediumPickerLogic.matches(entries, query: " sakura ").map(\.id) == ["gel"])
    #expect(MediumPickerLogic.matches(entries, query: "PRISMA").map(\.id) == ["prisma"])
    #expect(MediumPickerLogic.hasExactMatch(entries, query: "prismacolor "))
    #expect(!MediumPickerLogic.hasExactMatch(entries, query: "prisma"))
  }

  @Test func sectionsGroupByTypeAfterThisPage() {
    let acrylics = [
      ManagedListEntry(id: "acrylic-gel", name: "Acrylic gel set", type: "acrylic_gel_pen"),
      ManagedListEntry(id: "acrylic-paint", name: "Acrylic paint set", type: "acrylic_paint_pen"),
    ]
    let sections = MediumPickerLogic.sections(
      MediumPickerLogic.sorted(entries + acrylics), selection: ["ohuhu"])
    #expect(sections.map(\.title) == [
      "On this page", "Colored pencil · 2", "Gel pen · 1", "Other · 1",
      "Acrylic paint pen · 1", "Acrylic gel pen · 1",
    ])
    #expect(sections[1].items.map(\.id) == ["poly", "prisma"])
  }
}
