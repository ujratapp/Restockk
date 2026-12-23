# Next update (queued, NOT published)

The owner wants changes collected here and published together, not many updates in one day.
Add new changes to the branch `next-update`. Merge to `main` and publish only when he says so.
Live version: 59. This branch: 60.

## Before publishing
1. Run `database/33_update.sql` on the live Restockk database (not run yet; tested on a separate copy).
2. Delete this list's finished lines, merge to `main`, run "Build Restockk" with publish on.

## Ready
- Challan print: clear, smooth letters (exact printer dots, pure black), solid lines, "1 item".
- No second challan at "Mark packed" (saves paper). The 🖨 button still prints one with boxes and short items.
- Version number on the Account screen (stores/owner) and in the account menu (outlets, packer).
- Owner: Account > App versions: version and last opened, for the store and every outlet (needs update 33).
