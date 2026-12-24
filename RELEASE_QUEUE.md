# Restockk — waiting for the next release

Already in the code (main branch), NOT yet published to phones. Publish with
`gh workflow run build.yml -R ujratapp/Restockk --ref main -f publish=true` (bump `version:` in pubspec.yaml first),
then empty this list.

| Added | What | Who sees it |
|---|---|---|
| 24 Dec 2026 | Voice order: after speaking, a box shows the product (photo, name, quantity − / +) and asks "हाँ, जोड़ें · Yes, add" / "नहीं · No". No = nothing added, the words go into the search box. | Outlets |
| 24 Dec 2026 | Order screen: the empty "सामान जोड़ें · Add items" button under the mic is removed (only "Check order (N) →" when the cart has items). | Outlets |
| 24 Dec 2026 | Order screen: bigger product photo ("Skip" sits next to "Add" on one line). | Outlets |

Already live (database, no app update needed): 24 Dec 2026 — 4-piece buns hidden from outlets; Bun 4" orders always take the 15-pc packet (update 33).
