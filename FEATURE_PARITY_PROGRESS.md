# iOS ⇄ Web UI Feature Parity — Progress Tracker

## December 29, 2026 · Warehouse operations

The native client targets the [PR #550 snapshot at b41b3e5](https://github.com/laolinxiaolin/tire-shop/tree/b41b3e5a3257d5958ceb84c72140b47ae4cf62d5). The staff route comparison covers 81 page templates across 51 menu destinations, 28 other entry points and two links. It checks that screens are reachable. Use the scenarios below to check their behavior against a test server with the matching API.

| Where to check | What to try |
| --- | --- |
| Users, Employees, Warehouses | Link an active employee to a new login. Assign a manager to one warehouse and a clerk to that manager’s team. Change the clerk’s site and reopen the app. Confirm the previous cart and navigation are cleared. Change a commission payout selection and verify its funding account updates before confirmation. |
| Customers and sales | Set a warehouse price level, clear the override, and compare the result with the default. Edit local notes on a shared profile. Switch warehouses during a price review. Try to confirm a draft changed by another operator. |
| Inventory, transfers and receiving | Compare inventory with and without cost access. Dispatch stock, receive part at the destination, then resolve a shortage. Verify the separate receiving list for local staff. |
| Orders, approvals and returns | Check local preparation and head-office handoff controls. Review a refund under and over the manager limit in Stripe test mode. Check partial return tax, exchange pricing, warranty claims and linked replacement drafts. |
| Warehouse Accounts and Payment Accounts | Configure asset mappings and receipt accounts. Check opening allocations, shared clearing and payout reconciliation. Review site-specific cash, expenses, customer credit and supplier funding. |

Use `node scripts/verify-web-routes.mjs /path/to/tire-shop/apps/web` against that snapshot. The simulator suite uses fixture requests and includes local receiving, staff creation, customer pricing and account screens. Live payment settlement, warehouse cutover and production ledger reconciliation require separate verification. Existing servers without assignment fields keep their legacy session behavior. An explicit unassigned or incomplete local session cannot open the app.

## December 29, 2026

This pass compared controls and data within the [staff web console at 06ec87b](https://github.com/laolinxiaolin/tire-shop/tree/06ec87b3580898c76027146da4f5406889e20428/apps/web). The page count stayed at 79. Permissions and warehouse access determine which actions appear.

| Where to check | What to try |
| --- | --- |
| Inventory and SKU Management | Configure columns independently for each list. Inspect stock subtotals and select loaded rows. Edit item and product codes, notes, tire attributes and price tiers. Check the generated SKU preview on a new item. |
| Accounting → Monthly Sales | Reorder, hide and restore fields. Check salesperson, fulfillment, FET, address and tax source. The column lists follow the web keys for all 23 report fields, 13 inventory fields and 21 SKU fields. |
| Sales, Orders and Customer Relations | Select invoices and export lines, review fees and FET, request or perform a void, review partial handoffs and substitutions, edit follow-ups and interactions, and preview return values. |
| Purchasing and Suppliers | Filter and export the register, review shipment details, receive multiple contract lines, correct receipts, and inspect voided bills separately from open costs. Check the supplier directory and bank details on a draft vendor. |
| Payables, Receivables and Accounting | Apply store credit, review partial collections, inspect transfers and approval records, export cash accounts, and inspect FET sources and reversals. |
| Replenishment | Save filters, inspect the captured SKU scope, compare planned and baseline daily projections, review allocations and sales evidence, and verify substitution direction before approval. Live status refresh checks the original warehouse and snapshot. |
| Dashboard, More and Profile | Open notifications from the bell. Check unread counts and authorized links while the app is active. Review staff password generation and MFA recovery tools. |

Run the route comparison below and the TireShop test scheme. The simulator coverage uses fixture responses, including populated catalog, report and column editor screens. The route comparison cannot detect every action within an existing page. Confirm saved preferences across devices, role-specific access, and external integrations on a configured test shop before release. The one-cent overpayment guard remains for older server versions.

## December 28, 2026

The baseline is [tire-shop at 06ec87b](https://github.com/laolinxiaolin/tire-shop/commit/06ec87b3580898c76027146da4f5406889e20428). Run `node scripts/verify-web-routes.mjs /path/to/tire-shop/apps/web` to compare the current web route list with the iOS entry points. This covers 79 pages, including 49 menu destinations, 28 additional screens or actions, and the privacy and support links in Profile. The app also has a Tap to Pay destination.

| Area | Workflows added or extended |
| --- | --- |
| Storefront | Retail inquiries, pickup, order substitutions, storefront settings, visitor reports and contact directory |
| Sales and CRM | Freight, delivery fees, tax previews and overrides, price tiers, line exports, customer duplicates and follow-ups |
| Inventory | Workbook import, count worksheets, count entry, variance, approvals, posting, reversal and draft deletion |
| Purchasing | Suppliers, replenishment settings, run review, backtests, substitutions, warehouse access, order contracts, receipt corrections, SKU and batch links |
| Payments and returns | Invoice history, manual reversal approvals, card refunds, reader checks, return and exchange posting, warranty claims and supplier payments |
| Accounting | Period closing and reopening, warehouse performance, Stripe clearing, FET ledger and sources, statements and supporting documents |
| Administration | Profile, password rotation, email and authenticator MFA, recovery codes, QR upload links, tax data and approval history |

**Verification scope**. The route check detects changes to the page list. XCTest covers selected workflows using local data, including outer, unfolded and shared-window sizes on iPhone Duo. Compare each changed page's controls, permissions and API payloads when updating the baseline. Advanced replenishment settings include a JSON editor for complex records. Live server writes, external payment processing, camera capture and physical printing require separate integration checks.

## Earlier implementation notes

The dated notes below describe earlier versions. The December comparison above supersedes older limitations.

## How to add a module (repeatable pattern)
1. `TireShop/Destinations.swift` → flip `isBuilt: true` on the destination key.
2. `TireShop/RootViews.swift:172` → add `case "key": SomeNativeView()` to `DestinationView`.
   Detail push? add an `AppRoute` case (`RootViews.swift:3`) + branch in `switch route` (`:118`).
3. `TireShop/Services.swift` → add `…API` struct (use `query([...])` helper).
4. `TireShop/Models.swift` → add `Codable` structs mirroring `apps/web/lib/api.ts`.
5. UI from `SharedViews.swift` (`AsyncContentView`, `StatGrid`, `RowLine`, `AppTextField`,
   `PrimaryButton`) + `NativeComponents.swift` (`FilterChips`, `PaymentSheetNativeView`).
6. Edit `localization/messages.json`, then regenerate with `node scripts/generate-i18n-swift.mjs`.

---

## Phase 0 — Tooling fixes (do first)
- ✅ Verify generated translations with `node scripts/generate-i18n-swift.mjs --check`.
- ✅ Fixed `scripts/generate-xcodeproj.mjs` paths. This script hand-writes `project.pbxproj` with an explicit file list — **must rerun after adding any .swift file**.
- ✅ Rewrote `scripts/verify-swift-conversion.mjs` — dropped obsolete RN-source comparisons (src/ gone); kept braces/forced-cast/built-destination/pbxproj checks.
- ✅ Confirmed the committed pbxproj is the real build input. Loop each change: `node scripts/generate-xcodeproj.mjs && node scripts/verify-swift-conversion.mjs`.

## Phase A — Build the 9 placeholder modules
(simplest → most complex)
- ✅ **Notifications** — `NotificationsNativeView` (list + auto mark-all-read). Models `AppNotification`/`NotificationsPage` + `NotificationsAPI`. In `PlaceholderModules.swift`.
- ✅ **Monthly Sales** — `MonthlySalesNativeView` (date range, 5 stat cards, line list). Models `MonthlySalesReport`/`Row`/`Summary` + `MonthlySalesAPI`.
- ✅ **Brand Info** — `BrandInfoNativeView` + `BrandEditorView` (bilingual add/edit, swipe-delete). Model `BrandInfo` + `BrandsAPI` + `BrandCreateInput`.
- ✅ **Tire Attributes** — `TireAttributesNativeView` (3 sections, add/rename/toggle/delete). Extended `TireAttributesAPI` (create/update/remove) + inputs.
- ✅ **Web Orders** — `OrdersListNativeView` (status segmented filter) + `OrderDetailNativeView` (confirm→Sale / cancel, links to created sale). Models `Order`/`OrderLine`/refs + `OrdersAPI`. New `OrderScreens.swift`; `AppRoute.orderDetail` added.
- ✅ **Commissions** — `CommissionsNativeView` (status filter, ledger, sale links, pagination). Models `CommissionEntry`/refs + `CommissionsAPI`.
- ✅ **Customer Relations (CRM)** — `customer-relations/page.tsx` + `EmailComposeModal.tsx` · NEW API `/crm/follow-ups`, `/crm/at-risk`, `/crm/templates`, `…/interactions`, `…/email` · `CustomerRelationsNativeView` (3 tabs + email compose)
- ✅ **Employees** — `EmployeesListNativeView` + `EmployeeDetailNativeView` + `EmployeeEditorView` (search/status filter, create/edit, linked user picker for admins, commission summary, recent commission links, payout history, pay-out action). Models `Employee`/`CommissionPayout` + `EmployeesAPI`.
- ✅ **Vendors** — `VendorsListNativeView` + `VendorDetailNativeView` + `VendorEditorView` + `VendorRefundEditorView` (search/category/status filters, create/edit/deactivate, detail summary, recent costs/expenses/refunds, refund record/reverse). Models `Vendor`/`VendorDetail`/refund rows + `VendorsAPI`.

> Price Tiers is available from the menu. Tire Attributes is a separate destination.

## Phase B — Admin edit/action flows (read-only → CRUD)
(✱ = endpoints already in `Services.swift`, UI only)
- ✅ **Work Orders detail** ✱ — task add/toggle/delete + status (`WorkOrdersAPI.addTask/toggleTask/deleteTask/update`)
- ✅ **Users** ✱ — create modal, role Picker, active toggle, reset password, reset MFA
- ✅ **Roles** ✱ — tri-state permission editor (off/approval/granted), create/edit/delete non-system
- ✅ **API Keys** ✱ — create w/ scope checkboxes, one-time plaintext reveal, revoke
- ✅ **Approvals** ✱ — PENDING/MINE/HISTORY tabs, approve/deny (note), cancel-own, detail sheet
- ✅ **Shop Settings** — branding form ✱; general timezone ✱ + NEW `defaultTaxRate`; mail form (NEW `provider`/`secure`/`resendApiKey` on `MailPatchInput`); test mail ✱; NEW invoice-template; NEW logo upload/remove
- ✅ **Customer detail** — profile edit ✱, tax status ✱, documents ✱ (+NEW get/delete), NEW tags, NEW account/credit, NEW price tier, salesperson, storefront-access users, CRM cards

## Phase C — List search / filter / sort / mobile loading
(reuse `FilterChips`/`TireFilterOptions`; add shared search/loading patterns; avoid visible pagination on mobile)
- ✅ **Inventory** — `q`, `category`, `position`, `sortBy/sortOrder`, compact filter menu, hide-zero-stock toggle, pull-to-refresh, infinite scroll
- ✅ **Sales** — `q`, `status`, date-range presets (`from`/`to`), backend sort, pull-to-refresh, pinned search/filter header, and summary footer
- ✅ **Returns** — `status` filter, tappable rows, `ReturnDetailNativeView` via `ReturnsAPI.get`, and posted-return void action
- ✅ **Purchasing** — fixed container list decoding; added Containers/Suppliers tabs, search/status filters, supplier CRUD, container create/cancel, draft line/cost editing, receive/unreceive actions
- ✅ **Work Orders** — `status` filter

## Phase D — Payments & invoices
- ✅ **Invoice PDF** — `SaleDetailNativeView` invoice section "View invoice PDF" downloads via `InvoicesAPI.downloadPDF` ✱ and previews with shared `QuickLookSheet` (moved to `SharedViews.swift` + `PreviewFile`). Also "Print invoice" via `DocumentPrinter` (`UIPrintInteractionController` AirPrint sheet).
- ✅ **Invoice email** — `InvoiceEmailView` modal via `InvoicesAPI.email` ✱ (optional recipient, defaults to customer email; gated on `sales.manage`).
- ✅ **Quote PDF and email** — preview, print, share or email a saved quote.
- ✅ **Payment reversal and refund** — review invoice payments, request a manual reversal, or issue an authorized refund to the original card.
- ✅ **Payment links** — create and share a hosted checkout link from an invoice.
- ✅ **Stripe Terminal Tap to Pay** — in-person collection uses the Stripe Terminal SDK on a supported device.

## Backend follow-up — PR #355 multi-warehouse parity
- ✅ **Warehouses** — list/create/edit, set default, deactivate/reactivate, permission gating, and user home/storefront warehouse settings.
- ✅ **Stock transfers** — filterable list, detail, draft create/edit/delete, source availability, freight allocation, approval-aware posting, voiding, and accounting source links.
- ✅ **Location-aware operations** — sales, inventory, adjustments, containers, inventory counts, orders, returns, and profile defaults carry or display warehouse location.
- ✅ **Per-warehouse stock and cost** — inventory shows warehouse quantities, reserved-aware availability, and location-specific unit cost; sale/transfer entry prevents selling or moving reserved stock.

---

## Verification each phase
1. `node scripts/verify-swift-conversion.mjs` + `node scripts/generate-xcodeproj.mjs` (after Phase 0 path fixes).
2. Diff each screen's endpoints/fields against `apps/web/lib/api.ts` + the web page.
3. Build and test the TireShop scheme in Xcode, then check integrations in a test environment.
4. Permission gating matches web (`auth.has(...)` / `canActOrRequest`).

> The December 28 checks use the iPhone Duo simulator on iOS 27.3.

---

## Session log
- 2026-08-07: Ported backend PR #407 (supplier profiles + vendor fixes): new `SupplierDetailNativeView` in `TireShop/SupplierScreens.swift` — supplier profile with 6 summary stats (`GET /suppliers/:id`), info grid, and four paginated tabs (Containers/Bills/Payments/Warranty claims) via new `SuppliersAPI.containers/costs/payments/returns`; Bills tab has scope + status filters; payments open the shared `SupplierPaymentDetailSheet`; supplier rows in Purchasing now navigate to the profile. **Vendor detail** updated for the breaking response change: `VendorDetail` dropped `recentCosts/recentExpenses/recentRefunds` (now `summary` only) and the three activity lists load from the new paginated `VendorsAPI.costs/expenses/refunds` with per-list paging. New models `SupplierSummary`/`SupplierDetail`/`SupplierContainerRow`/`SupplierCostRow`/`SupplierPaymentRow`/`SupplierReturnRow`; `AppRoute.supplierDetail` added. Regenerated `TireShop.xcodeproj`; verifier green, `xcodebuild` build + full test suite passed on iPhone 17 simulator.
- 2026-07-18: Closed the native-app gap for backend PR #355: added warehouse administration, stock-transfer workflows, per-location stock/cost, reservation-aware availability, and warehouse propagation across sales, purchasing, inventory counts, users, settings, finance, orders, and returns. Regenerated the Xcode project/localization catalog; verifier, Swift parse, JSON decode smoke tests, and generic iOS Simulator build (arm64 + x86_64) passed.
- 2026-06-30: Plan + tracker created; explored iOS app + web UI.
- 2026-06-30: Phase 0 tooling fixed (xcodeproj generator + verifier paths). Built Phase A simple modules: Notifications, Monthly Sales, Brand Info, Tire Attributes (all in new `TireShop/PlaceholderModules.swift` + models in `Models.swift` + APIs in `Services.swift`, wired in `Destinations.swift`/`RootViews.swift`). Plus **Web Orders** (`OrderScreens.swift`). Verifier green: 20 swift files, 26 built destinations. **Not yet compiled in Xcode** (no toolchain on Linux).
- 2026-06-30: Added **Commissions** native ledger from `employees/commissions/page.tsx`: status filter, paginated list, sale detail navigation, `GET /employees/commissions` API wrapper, and commission models. Verifier green: 20 swift files, 27 built destinations.
- 2026-06-30: Added **Employees** native module from `employees/page.tsx`, `[id]/page.tsx`, and `EmployeeModal.tsx`: list search/status filtering, create/edit sheet, detail profile/compensation, linked user picker, commission summary, recent commissions, payout history, and payout action. `xcodebuild` succeeded on iPhone 17 simulator.
- 2026-06-30: Added **Vendors** native module from `vendors/page.tsx` and `[id]/page.tsx`: list filters, create/edit/deactivate, spend summary, recent costs/expenses, refund history, refund record, and refund reverse. `xcodebuild` succeeded on iPhone 17 simulator.
- 2026-06-30: Added **Customer Relations (CRM)** native module: follow-up filters/actions, at-risk customer outreach, call logging, email compose with templates, template CRUD, CRM models, and `/crm` API wrappers.
- 2026-06-30: Added **Work Orders detail actions**: status/bay/notes editor, task add/toggle/delete, status-filtered list, and service wrapper fixes for the live `/work-orders` response shape.
- 2026-06-30: Added **Admin action flows**: Users create/edit/reset actions, Roles tri-state permission editor, API key create/reveal/revoke, and Approvals tabs/detail/decision actions.
- 2026-06-30: Added **Shop Settings actions**: branding/general/mail edit forms, default tax rate, SMTP/Resend mail settings, test email, invoice email template, and logo upload/remove. Verifier and iPhone 17 simulator build passed.
- 2026-06-30: Added **Customer detail actions**: profile edit, tags, tax status, document upload/preview/delete, storefront logins, account/credit controls, price tier, salesperson, payment links for open invoices, and CRM relationship/interactions/follow-ups.
- 2026-07-01: Added **Inventory list search/filter/sort controls**: native `q`, category, position, backend sort field/order, pull-to-refresh, and quote-selection compatibility. Verifier green: 26 swift files, 30 built destinations.
- 2026-07-01: Refined **Inventory/Sales mobile lists**: compact inventory search/filter toolbar, hide-zero-stock toggle, infinite scroll instead of visible pagination, pinned Sales title/search header, and Sales `q` search. Verifier and iPhone 17 simulator build passed; fresh build launched in Simulator.
- 2026-07-01: Completed **Sales/Returns Phase C parity**: Sales gained status/date/sort filters and summary totals from `/sales`; Returns gained status chips, tappable detail navigation, richer return detail rendering, and `POST /returns/:id/void`. Verifier and iPhone 17 simulator build passed.
- 2026-07-01: Fixed **Purchasing** native page: split container list/detail models to match the API list payload, added container search/status filters, supplier search, and a segmented Containers/Suppliers view. Verifier and iPhone 17 simulator build passed.
- 2026-07-01: Expanded **Purchasing** native parity: added supplier add/edit/delete, new container creation, container cancellation, editable draft header/lines/costs, SKU picker for container lines, status advance, receive, and unreceive. Verifier and iPhone 17 simulator build passed.
- 2026-07-01: Started **Phase D**. Added **Invoice PDF** + **Invoice email** to `SaleDetailNativeView`: "View invoice PDF" downloads via `InvoicesAPI.downloadPDF` and previews in a shared `QuickLookSheet` (extracted from `CustomerDetailScreens` into `SharedViews.swift` with a `PreviewFile` wrapper); "Email invoice" opens `InvoiceEmailView` (optional recipient, blank = customer default, gated on `sales.manage`); "Print invoice" downloads then presents the AirPrint sheet via shared `DocumentPrinter`. Xcode build passed.
- 2026-07-01: Rebuilt all **Finance** modules to full web parity in new `TireShop/FinanceScreens.swift` (old read-only stubs removed from `FeatureScreens.swift`). **Money**: Receivables/Payables/History tabs (permission-gated like web), AR/AP totals + 4-bucket aging strips, client search, infinite scroll, statement PDF QuickLook + email-statement sheet, Collect modal (method/reference/quick-split/oldest-first/per-invoice allocations/fee note → `POST /receivables/pay`), Pay-vendor modal (funding account default 1020, paid-on date, per-cost Full/Skip, overpay guard, pending-approval warning → `POST /payables/pay`), numbered receipt (rc-) & supplier-payment (pmt-) document lists with detail sheets and reverse actions. **Accounting**: P&L (date range) / trial balance / journal tabs; journal shows per-line ±amounts, reversal flag, and links to source sale/container/inventory-count. **Cash Accounts**: balance cards + total position, per-account history sheet (`GET /accounting/accounts/:code/history`), transfers with undeposited-check deposit picker + reverse, operating expenses with record/reverse + receipt attachments (upload/preview/delete via multipart + QuickLook), payment-method add/toggle/delete. **FET**: quarterly Form 720 table (overdue + EFTPS deposit flags, per-quarter Paid/Pay), record payment modal, payment history with reverse. **EOD**: date picker, 4 stat cards, sales/payments (byMethod chips)/expenses tables, P&L, cash movement. New models + `MoneyAPI`/`AccountingAPI`/`CashAccountsAPI`/`FetAPI` endpoints in `Services.swift`/`Models.swift`. NOTE: `node` is not installed on this Mac — `project.pbxproj` was hand-patched with the generator's exact sha1-derived IDs for `FinanceScreens.swift`, and the verifier checks were replicated in Python (all green). Xcode build passed on iPhone 17 simulator. Skipped: xlsx exports (consistent with other iOS ports) and the gateway-gated Stripe reconciliation sub-page.
