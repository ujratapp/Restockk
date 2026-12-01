# Restockk — Developer Handover

*Wrapstick's Ordering App*. Written 26 Nov 2026. State of the code at this point: **build v22 published**, with **uncommitted-to-build changes after v22** (see §11).

Owner / product person: **Mohammed Naeem** (Wrapstick, Khatri Trading Company). He is not a developer; he wants plain, step-by-step instructions and short messages. He runs builds himself by double-clicking a `.bat` file.

---

## 1. What the app does

Restockk replaces the old way the **central store** supplied the Wrapstick outlets (a WhatsApp group for orders, handwritten challans, evening billing in Tally).

- **Outlets / franchisees** order goods in the app, see their order status, the bus details and photos of what was sent, their **bills, payments and ledger** (read from Tally), and a **credit-limit reminder**.
- **The store manager** approves and edits orders, then releases the bills to Tally (**"Push to invoice"**). The manager also handles new-outlet opening kits, items, outlets (parties) and photos.
- **The packer / dispatcher** packs from a pick list, marks short items, enters box counts, bus details and photos, and prints a **delivery challan**.
- **The owner** can do all of the above and switch into any role or outlet (**"View as"**). He also has a **private manufacturing unit** section for spices, where the recipes are secret.
- **Tally Prime** stays the accounting system. The app **reads** stock, rates and balances from Tally and **writes** Bills of Supply (sales) and Purchase bills into it.

There are two firms (separate Tally companies, both on composition GST): **Khatri Trading Company** and **Classic Food**. One order can produce **one bill per firm**.

---

## 2. Quick facts

| | |
|---|---|
| App name | **Restockk** (Flutter package name is still `wrapstock`, folder `C:\wrapstock`) |
| Platforms | Windows desktop (store PC, owner PC) + Android phones |
| Backend | **Supabase** project `apzbjbkgjkmajbnhsxtj` (Mumbai). URL + *publishable* key in `lib/config.dart` |
| Auth | Supabase email/password. Short logins like `kota` become `kota@wrapstock.app` (`loginEmail()` in config.dart) |
| Accounting | **Tally Prime 6.0 (Edit Log)** on the **store PC**, XML over HTTP on `localhost:9000` |
| Build PC | Owner's PC (user folder `C:\Users\CHIRAG`), project at `C:\wrapstock`. **Not** the same PC as Tally |
| Current build | `pubspec.yaml` → `version: 1.0.22+22` (last built: v22) |
| Code size | ~8,500 lines Dart in `lib/`, 15 SQL files in `database/` |
| Main packages | supabase_flutter, xml, archive, pdf, printing, file_picker, image_picker, audioplayers, package_info_plus, open_filex, path_provider, intl |

There is **no git repository**. The working copy on `C:\wrapstock` is the only source of truth. **Setting up git should be your first task** (§12).

---

## 3. Roles and screens

Roles live in `profiles.role`: `admin` (owner), `store` (store manager), `helper` (packer / dispatcher), `unit` (manufacturing), `party` (outlet). `home.dart` → `HomeGate` reads `whoami()` and opens the right shell.

### Owner (`admin`) and store manager (`store`): `StoreShell`
Left rail on wide screens, bottom bar on phones:

| Tab | File | What it does |
|---|---|---|
| **Orders** | `orders_page.dart` | List by status, with sound alerts for new orders and short items. Order detail: approve / edit quantities and rates / reject, **Payment received** for machine bookings, **change company** of a line (update 15), Tally bill status + Try again. App bar: **Push to invoice (n)**, **New outlet goods**, choose challan printer |
| **Items** | `items_page.dart` | Items synced from Tally: app category, visible, "on request", "Name shown to outlets", photo. **🖼+ Import photos** (Windows): folder with `photos.txt` |
| **Parties** | `parties_page.dart` | Outlets: credit limit, phone, make login. Tap → `PartyDetailPage` (outstanding, orders, bills, ledger). **Import outlets sheet** (xlsx: create logins in bulk) |
| **Tally** | `tally_page.dart` | Sync now / auto-sync on this PC, check connection, firm → Tally company mapping, **Bills into Tally: Off / TEST copies / REAL companies**, test company names, Send bills now |
| **Logins** (owner only) | `logins_page.dart` | All logins, on/off switch, **reset password** (lock icon), **Publish app update**, + Staff login |
| **Unit** (real owner only) | `unit_page.dart` | Manufacturing: Stock · Make · Send · Setup (§6.6) |
| **Account** | `home.dart` (`AccountPage`) | Name, **View as…** (owner), Change password, Log out |

### Packer (`helper`)
`OrdersPage(helper: true)`, titled "Packing & dispatch". It shows approved / packed / dispatched orders and no money. Pick list with ticks and a **Short** button → **Packed** (asks for the box count, prints the challan on Windows) → **Dispatch** (bus name / number, driver phone, times, boxes, number-plate + boxes photos). The packer can also change the company of a line.

### Outlet (`party`): `PartyShell`
- **Shop** (`shop_page.dart`): photo grid, search, categories. Since update 15: **one product per name + unit**, every product shows as available, **no prices except machines**. Machines show **Book to Buy** (prepaid booking).
- **My orders** (`party_orders.dart`): status, bus details, dispatch photos, booking payment status.
- **My account** (`party_account.dart`): amount due per firm, credit bar, Ledger / Bills / Payments, bill detail + PDF, statement PDF.
- **Credit reminder**: dialog at open, on resume and every 2 h, plus a red strip when over the limit (`home.dart` PartyShell).

### Manufacturing (`unit`)
There is no separate staff use. The `unit` role shows `UnitPage` **only for the real owner** (via View as). Anyone else gets "used by the owner only".

### Cross-cutting
- **First login / after a reset**: `profiles.must_change` → `ChangePasswordPage(first: true)` before anything else.
- **View as** (owner): orange bar "Viewing as: X · Switch · Back to Owner". It is **real**: actions are done as that role or outlet (§6.4).
- **Self-update**: `updater.dart` checks `app_versions` at start-up (§8).

---

## 4. Main flows

### 4.1 Order life cycle
`placed` → (manager) `approved` → (packer) `packed` → (packer) `dispatched`. Side exits: `rejected` (store), `cancelled` (outlet, only while `placed`).

- `place_order` (outlet) picks rates server-side (`rate_for` = party price level or the firm's normal level). Since update 15 it also **picks the firm** (`pick_item`: the same-name item with enough stock).
- **Machines** (`category like 'machine%'`) go into a **separate booking order** (the shop splits the cart). Trigger `trg_order_booking` sets `orders.booking`. Trigger `trg_booking_paid` **blocks approval until `booking_paid()`** is called ("Payment received").
- `approve_order` requires a price on every line, sets totals and calls `refresh_order_invoices` (one `order_invoices` row per firm).
- **Push to invoice** (update 15): approved bills wait with `pushed_at = null` until the manager presses the button (`tally_push_invoices`). Only pushed bills go to Tally.
- Packing: `pack_line`, `mark_packed_boxes`; trigger keeps `orders.short_count` up to date (alerts the manager). Dispatch: `dispatch_order` with photo URLs from the `photos` bucket.
- The challan (`slip.dart`) shows names and quantities only (packed quantity if short), plus boxes and signatures.

### 4.2 New outlet goods (opening kit)
Orders → **New outlet goods** (`opening_page.dart`).
- 130 checklist lines in 13 sections (from the owner's PDF checklist), table `kit_lines`. Each line has ILIKE `patterns` to find **related store items**; `kit_catalog()` returns them with current stock.
- Quantities start **blank**. Only in-stock (or on-request / machine) items can be filled. Lines with no store item (veggies, furniture…) get an **Arranged** tick + note.
- **New outlet** button: creates a `parties` row (`tally_ledger` = name, state, GSTIN, credit limit). The Tally **ledger is auto-created** when its first bill fails with "ledger does not exist" (§5.3).
- Drafts autosave to `opening_kits`. Copy quantities from an earlier outlet; print / share a PDF checklist; edit the checklist (add line, always-include item, remove line).
- **Create order** → `kit_place_order`: one **approved** order with `orders.opening = true`, booking forced off.

### 4.3 Credit, bills and ledger for outlets
- `parties.credit_limit` (default 50,000). `my_credit()` returns limit + outstanding (outstanding = sum of Tally balances in `party_balances`).
- Bills and payments come from Tally vouchers into `party_entries` (§5.2). Only the **current financial year** is loaded (decision); the amount due still includes older balances.

---

## 5. Tally integration

All Tally traffic comes from **one Windows PC** with Tally open (the store PC) that has **"Sync automatically"** on. Code: `tally.dart` (raw XML client) + `tally_sync.dart` (singleton `TallySync`, timers).

### 5.1 Reading (sync)
`syncNow()` loops over each firm in `firms` (matched to an open Tally company by `tally_company`):
1. `stockItems` + `debtors` → `tally_sync_firm(p_firm, p_items, p_parties)`. This upserts items (stock, rate, price levels, Tally group), parties (by ledger name) and `party_balances`. New items get an **app category** via `app_category()`; existing app categories are never overwritten.
2. **Vouchers** (bills / receipts with a party) → `tally_sync_entries(p_firm, p_from, p_to, p_entries)`. This replaces everything for that firm in that date range, so edits and deletes in Tally are reflected.
   - **Light requests**: only `AllLedgerEntries` + `AllInventoryEntries`, a filter `NOT $$IsEmpty:$PartyLedgerName AND $Date >= ##SVFromDate AND $Date <= ##SVToDate`, and a 90 s timeout.
   - **Catch-up**: **15 days per sync** from 1 April (setting `entries_upto_<firmId>`), then the **last 7 days** every sync.
   - **On failure**: no bill reading for **60 minutes** (`entries_fail_<firmId>`).
3. `last_sync` and `tally_report` are written to `settings`.

### 5.2 Writing sales bills
`sendBills()` runs on its own timer:
- Mode in `settings.tally_write`: `off` / `test` / `live`. **Currently `test`**: bills go to the **TEST copy** companies (`firms.test_company`, e.g. "Classic Food TEST"), never to the real ones. **Only the owner switches to REAL**, on the Tally screen. Do not switch it for him.
- Queue: `tally_invoice_queue(p_target)`. After update 15, only **pushed** bills, plus cancellations and test-to-live re-sends.
- Voucher XML: `TallySync._voucher()`.
  - Bill of Supply in item-invoice view.
  - `REMOTEID = wrapstock-<orderId>-<firmId>` so Alter/Delete are idempotent.
  - Party line negative with bill allocation `WS-<order_no>`.
  - Inventory lines with batch allocation in the firm's godown and an accounting allocation to `firms.sales_ledger`.
  - Narration "Restockk order N".
- The result is parsed from `CREATED/ALTERED/DELETED/LASTVCHID/LINEERROR`. The voucher number is fetched with `voucherNumber()` (all vouchers of the day, matched by MasterID / RemoteID). `tally_invoice_done(...)` stores the status.
- If a bill's company isn't open in Tally, it **waits** (no error).

### 5.3 Auto-creating ledgers
- If a bill import fails with *"… 'X' does not exist"* for the party ledger, `_makeLedger()` creates it (`<ID>All Masters</ID>`, parent **Sundry Debtors**, address / state / phone / GSTIN from `parties`) and retries once.
- The same mechanism creates the supplier **"Classic Foods Manufacturing Unit"** under **Sundry Creditors** for unit purchases.
- Ledgers are created **in the target company only**: TEST copies while in test mode.

### 5.4 Purchase bills from the manufacturing unit
- `unit_send` creates `unit_transfers` grouped by `group_id`: one group per store firm = **one Purchase voucher**.
- The store PC calls `unit_purchase_queue` → `_purchase()` XML. Party is `firms.unit_party_ledger` (= "Classic Foods Manufacturing Unit"), purchase ledger `firms.purchase_ledger` ("Purchase A/c"), REMOTEID `restockk-unit-<group>`, then `unit_purchase_done`.
- These follow the same Off / TEST / REAL mode.

### 5.5 Timers (check before relying on them)
- **Code on `C:\wrapstock` now**: `every = 15 min` (reading), `billEvery = 2 min` (writing).
- **The owner last asked for** reading every **5 min** and bills every **20 min**. That edit was made but **did not reach the PC copy** (see §11).
- Reading and writing **never run at the same time** (`busy` / `_billing` guards). This, plus the lighter voucher requests, fixed the **Tally hanging** on 26 Nov.
- Some UI text on the Tally screen still says "every 5 minutes" / "every minute". It is out of date.

### 5.6 Tally XML lessons
- Tally's HTTP `Content-Length` is often wrong. `Tally.post()` uses a raw socket and reads until close.
- Clean invalid XML characters before parsing (`Tally.parse`). Decode `&apos;` etc. in error messages.
- Collections with `SVFROMDATE` / `SVTODATE` (yyyymmdd) **plus** an explicit date filter. Without the filter the export can be huge.
- A request that times out on our side **keeps running inside Tally**, and repeating it makes Tally hang. Keep requests small.
- The party ledger line's sign decides debit / credit (negative = debit).

---

## 6. Database

Supabase Postgres with **row-level security on everything**. All money, stock and status changes go through **`security definer` RPCs**; the app never updates those tables directly. Helper functions: `my_role()` (effective role, aware of View as), `my_party()`, `is_staff()` (admin / store), `is_owner()` (real owner, ignores View as).

### 6.1 Tables
| Table | Purpose |
|---|---|
| `profiles` | login → role, name, `party_id`, `login`, `active`, `must_change`, `act_role` / `act_party` (View as) |
| `parties` | outlets: `tally_ledger` (unique, exact Tally name), phone, address, state, gstin, `credit_limit`, `price_level`, active, outstanding |
| `firms` | the two Tally companies: `tally_company`, `test_company`, sales / purchase type + ledger, `unit_party_ledger`, godown, `normal_level` |
| `items` | from Tally: `firm_id`, `tally_name`, `name` (shown to outlets), unit, rate, stock_qty, category (app), tally_group, visible, on_request, image_url, sort_order |
| `item_prices` | other Tally price levels (e.g. Indore) per item |
| `party_balances` | balance of each party in each firm |
| `party_entries` | bills / receipts from Tally: firm, guid, type, no, date, debit, credit, narration, reference, `items` jsonb, `order_id` link |
| `orders` | party, status, totals, notes, approval / packing / dispatch fields, `boxes`, photo URLs, `short_count`, `booking`, `paid_at/_note/_by`, `opening`, tally_status / vch_no / error |
| `order_lines` | item, qty_ordered, qty, rate, amount (generated), packed, packed_qty |
| `order_invoices` | one per order × firm: amount, status (pending / sent / error / cancel / deleted), `tally_target`, tally_guid, vch no, error, `pushed_at` |
| `settings` | key / value: `tally_write`, `tally_url`, `last_sync`, `tally_report`, `entries_upto_*`, `entries_fail_*`, `tally_unit_party`… |
| `app_versions` | published builds per platform (url, build, notes, required) |
| `kit_lines`, `opening_kits` | opening checklist + drafts |
| `unit_materials`, `unit_receipts`, `unit_products`, `unit_recipes`, `unit_batches`, `unit_batch_inputs`, `unit_transfers` | manufacturing (owner only) |

Storage buckets: **`releases`** (public: app update files, the owner uploads) and **`photos`** (public: item and dispatch photos, staff upload; paths `items/{id}.jpg`, order photos).

### 6.2 SQL files (run in order in Supabase → SQL Editor; all are safe to re-run)
| File | What it adds |
|---|---|
| `1_setup.sql` | base schema, roles, RLS, order RPCs, unit tables |
| `2_update.sql` | firms, `party_balances`, `order_invoices` + `refresh_order_invoices`, claim_admin, whoami |
| `3_update.sql` | `profiles.login`, parties can read firm names |
| `4_update.sql` | `app_versions` + `releases` bucket (self-update) |
| `5_update.sql` | price levels (`item_prices`, `rate_for`), on_request, `my_shop`, `tally_sync_firm` |
| `6_update.sql` | Tally bills: `test_company`, `tally_write`, `tally_invoice_queue/done/retry` |
| `7_update.sql` | photos bucket, packing (`pack_line`, `mark_packed_boxes`), `dispatch_order` |
| `8_update.sql` | `short_count` + trigger |
| `9_update.sql` | `app_category()` (14 app categories), credit limit, `my_credit`, `tally_sync_entries` |
| `10_update.sql` | `must_change`, `password_changed`, `admin_reset_password` (bcrypt via `extensions.crypt`), default credit 50,000 |
| `11_update.sql` | View as: `act_role/act_party`, new `my_role/my_party/whoami`, `act_as`, `act_parties` |
| `12_update.sql` | machine bookings: `booking`, triggers, `booking_paid` |
| `13_update.sql` | opening kits: `kit_lines` (+130 seed rows), `opening_kits`, `kit_catalog`, `kit_place_order`, parties state / gstin, `orders.opening` |
| `14_update.sql` | unit made owner-only (`is_owner`), `unit_send`, `unit_cancel_send`, `unit_delete_batch`, `unit_purchase_queue/done/retry` |
| `15_update.sql` | one product per name + unit (`item_group`, `pick_item`, new `my_shop`/`place_order`), `order_options` + `swap_line_item`, **Push to invoice** (`pushed_at`, `tally_push_waiting`, `tally_push_invoices`, new queue) |

Updates 1–14 are confirmed applied. **Update 15: not verified.** It was written after my last check, and the app has fallbacks "if update 15 not run yet". Check in Supabase that `tally_push_invoices` exists.

### 6.3 How SQL has been applied
Through the Supabase dashboard SQL editor, by the owner signed in. Statements that drop policies or triggers trigger a "Potential issue detected" confirm dialog. **Never** put the service-role key or DB password in the app or in chat; the app only uses the publishable key + RLS.

### 6.4 View as: important details
- Effective role = `act_role` when the real role is admin. RLS therefore behaves exactly like that role or outlet, so actions are real (orders placed as an outlet are real orders).
- `is_owner()` ignores View as, which keeps the unit and the "switch back" working.
- `TallySync.paused = true` while viewing as someone else: the Tally PC stops syncing until **Back to Owner**.
- The state persists across restarts and devices until switched back.

### 6.5 Passwords
- `admin_reset_password` writes `auth.users.encrypted_password` with bcrypt and sets `must_change`.
- First-login passwords (from the outlets sheet) are word + 3 digits (e.g. `mango427`), changed at first login.
- `D:\Product images\Restockk_outlets_logins.xlsx` holds those first passwords. **Treat it as sensitive.** Don't share it, don't commit it.

### 6.6 Manufacturing unit (owner only)
- Materials (stock, weighted average cost, low level) and receipts.
- Products: spices linked to a store `items` row, with `transfer_rate`.
- Recipes: quantity per 1 unit of product.
- Batches deduct the actual inputs; batches can be undone.
- Send → purchase bill (§5.4); a sending can be cancelled while not yet in Tally.
- The unit is **not** a Tally company. Only the purchase appears in Tally (Classic Food).

---

## 7. Code map (`lib/`)
| File | Role |
|---|---|
| `main.dart` | Supabase init, theme, `HomeGate` |
| `config.dart` | URL / key, appName, login helpers, `rs/qty/n/when`, status labels, `niceError` |
| `home.dart` | `Me` (role, party, flags), `HomeGate`, View as banner + dialog, `StoreShell`, `PartyShell` (credit reminder), `AccountPage`, `LogoutButton` |
| `login_page.dart` | login with logo + tagline |
| `password_page.dart` | change password, `resetPasswordDialog`, `easyPassword()` |
| `orders_page.dart` | orders list / detail, approve, packing, dispatch, booking payment, push to invoice, swap company, alerts |
| `shop_page.dart` | outlet shop + cart (booking split) |
| `party_orders.dart` / `party_account.dart` | outlet orders; account / ledger / bills + `PartyDetailPage` |
| `items_page.dart` | items, photos, bulk photo import |
| `parties_page.dart` | outlets, logins, xlsx import |
| `opening_page.dart` | new outlet goods |
| `unit_page.dart` | manufacturing |
| `logins_page.dart` / `publish_page.dart` / `updater.dart` | logins, publish, self-update |
| `tally.dart` / `tally_sync.dart` / `tally_page.dart` | Tally client, background sync / bills / purchases, Tally screen |
| `slip.dart` | delivery challan PDF (80 mm thermal) |
| `photos.dart` | pick / upload / show photos |
| `alert.dart` | ding sound (`assets/sounds/ding.wav`) |
| `xlsx_read.dart` | tiny xlsx reader (first sheet) |

---

## 8. Build, publish, self-update

### Build (owner's PC)
Double-click **`C:\wrapstock\Build WrapStock.bat`**. It:
1. Kills the running app.
2. Sets `GRADLE_USER_HOME` / `PUB_CACHE` to `D:\dev_cache` (C: was full).
3. **Bumps the version**: one number, `1.0.N+N`.
4. Runs `flutter pub get`, then `flutter build windows --release` and `flutter build apk --release --target-platform android-arm64`.
5. Copies the output to `release\WrapStock_windows\` and makes:
   - `release\Restockk_windows_vN.zip`, made with **`tar`**. Not PowerShell's Compress-Archive: its folder entries caused the update loop.
   - `release\Restockk_phone_vN.apk`.
6. Recreates the desktop shortcut **Restockk.lnk**.

A failed build still uses up the version number; that's harmless.

### Publish
In the app: **Logins → Publish app update** → pick the zip + apk. This uploads to the `releases` bucket at `{platform}/WrapStock_v{build}.{ext}` and upserts `app_versions`. The file name must match `_v(\d+)\.(apk|zip)$`.

### Self-update
- **Windows**:
  - The app downloads the zip and extracts it over its own folder, skipping folder entries.
  - Locked files are renamed to `*.old` and removed at the next start.
  - The "tried build" and log files live in `%TEMP%`, so a broken update doesn't loop.
  - Manual fallback: `Install WrapStock update.bat`.
- **Android**: downloads the APK and opens the installer.

### Environment gotchas
- **`windows/runner/Runner.rc` CompanyName = `com.khatri`, ProductName = `wrapstock` must not change.** `path_provider` derives the data folder from them. Changing them logged everyone out and turned off auto-sync on the store PC (happened in v15, reverted in v16). The display name "Restockk" lives in FileDescription and `main.cpp`.
- `android/gradle.properties`: `kotlin.incremental=false`. Needed because the pub cache is on D: while the project is on C:.
- Android label "Restockk" (manifest); icons are in mipmaps and `windows/runner/resources/app_icon.ico`.
- APK signing: currently the **debug / default key**. A proper release keystore is still to do. The owner must type its password himself; never re-run the old signing-key script.
- The store PC's app folder is `C:\WrapStock`. Don't rename it.

---

## 9. Decisions and why

| Decision | Why |
|---|---|
| Supabase + RLS + definer RPCs | One backend for Windows + Android, no own server. Clients can't fake prices, stock or status |
| Tally stays master for stock, rates and accounts; app reads it | The owner keeps his accounting; no double entry |
| Only the store PC talks to Tally | Tally is local (`localhost:9000`). One writer avoids duplicate bills |
| **TEST copies first**, REAL switched by the owner only | Bills land in his books. He verifies before going live |
| One bill **per firm** per order | Two composition firms; each item belongs to one firm |
| **Push to invoice** (update 15) instead of billing at approval | Lets the manager fix companies and quantities first, and bill in batches (later decision; supersedes "bill on approval") |
| **One product per name + unit** across firms (update 15) | The same product exists in both firms; outlets shouldn't care. The order takes the firm with stock; staff can swap |
| Outlets see no prices (except machines), all items "available" (update 15) | Bill comes later in the app; supersedes the earlier "hide out-of-stock" rule |
| App categories independent of Tally groups | Tally groups are messy (duplicates, "Xyz"); available categories first, Machines last |
| Machines = prepaid booking, approval blocked until payment | Machines are paid upfront and sent after payment |
| Outlet logins named after the outlet + easy first password + forced change; owner can reset | Easy rollout to ~46 outlets; no email needed |
| Default credit limit 50,000; reminders at open / resume / 2 h | Owner's rule; he adjusts per outlet |
| Only current financial year of bills loaded | Enough for outlets; much lighter on Tally |
| Small, spaced Tally requests | Big voucher exports froze Tally (26 Nov) |
| View as = real acting (not read-only) | The owner also works as packer, manager and client (he owns some outlets) |
| Unit owner-only (`is_owner`), unit not in Tally, purchase from "Classic Foods Manufacturing Unit" at a set price | Recipes are secret; store stock rises through a normal purchase |
| New-outlet ledgers auto-created in Tally on first bill | Owner wanted "add here → Tally gets it by itself" |
| No WhatsApp; photos of bus plate and boxes in the app | Ordering and dispatch fully in the app |
| Real product photos only (store phone), no internet images | Owner's choice |
| Build caches on D:, `tar` zips, version = one number | C: full; zip update loop; simple names for the owner |

---

## 10. Data / content status
- ~46 outlet logins created (sheet import). **Udaipur Fatehpura** and **Udaipur University** failed and must be made by hand (Parties → Make login). `1noroad` and `soharenterprisesindore` were renamed by the owner. `testmode` (Zabair Ji) is the test outlet and is switched off.
- 179 of 274 items have photos (`C:\wrapstock\photos_import` + `D:\Product images`). The rest are listed in `D:\Product images\Restockk_item_photos_filled.xlsx`, sheet "Still missing".
- `party_entries` was **empty** at the last check. The new gentle reader fills it about 15 days per sync once the store PC runs a build ≥ v21 with auto-sync on.
- The unit has no data yet (materials, spices and recipes to be entered by the owner).

---

## 11. Known issues / to verify first
1. **Update 15 may not be applied** in Supabase. Verify (`select proname from pg_proc where proname = 'tally_push_invoices'`). If missing, run `database/15_update.sql`.
2. **Code changed after v22 was built** (`15_update.sql`, `items_page`, `orders_page`, `shop_page` were saved later). Build v23 after verifying update 15.
3. **Tally timers mismatch**: the owner asked for **reading every 5 min, bills every 20 min**, but `lib/tally_sync.dart` on the PC has 15 / 2. Confirm with him, then set `every` / `billEvery`. With Push to invoice, a short bill timer is fine.
4. Out-of-date text on the Tally screen: "every 5 minutes", "every minute", "Make the bill in Tally when an order is approved" (now: after Push to invoice).
5. Outlets' bills / ledger only appear after the catch-up finishes. Watch `settings.entries_upto_*` and `entries_fail_*`.
6. Tally hanging was fixed by design but not yet confirmed in production. If it recurs, lower the 15-day chunk further or move the voucher reading off peak hours.
7. `kit_lines` patterns are heuristic (e.g. both Veg Patty lines show the same patties; "Black Pepper" has no store item yet).
8. The `items_page` "Name shown to outlets" now merges products across firms; a typo can split or merge wrong products.
9. The Android APK uses the debug signing key (§8).
10. `README.md` is still the Flutter template.
11. No automated tests. SQL was tested on a local Postgres copy with a mock `auth.uid()` (`test.uid` setting) before going live.
12. GSTIN is written to Tally with the legacy `<PARTYGSTIN>` tag; untested on Tally Prime 6 masters.

## 12. Planned next
- **Put the project in git** (exclude `build/`, `.dart_tool/`, `release/`, any xlsx with passwords).
- Owner switches bills to **REAL** after checking a few TEST bills (his action, on the Tally screen).
- Packer login for the store team; update all phones; **thermal printer** setup on the store PC (challan printer chooser exists).
- Remaining item photos; make the two Udaipur logins.
- Manufacturing: the owner enters materials, spices, recipes and prices; first real batch and sending; check the Purchase bill in the TEST copy.
- Proper Android release keystore.
- Possibly: notifications (push) for orders and credit reminders instead of in-app only; reports (sales per outlet, unit cost per batch vs transfer price).

## 13. Rules that were agreed (please keep)
- Never ask for or store the Supabase **service-role key** or DB password. App = publishable key + RLS only.
- The owner types all passwords, OTPs and payment details himself. Don't tick third-party terms for him.
- Don't switch Tally bills to REAL on his behalf.
- Don't call Supabase APIs with his dashboard session token.
- The outlet logins sheet with passwords stays local (imported in the app); don't upload it anywhere.
- Write to him in short, simple steps; one thing at a time.
