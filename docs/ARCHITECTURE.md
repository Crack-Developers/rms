# CampBee RMS — System Architecture

## 1. Architectural Style: Local-First Modular Monolith

CampBee RMS is a **local-first, offline-capable Restaurant Management System** designed as a modular monolith running on the front-desk computer (Linux during development, Windows in restaurant deployment), serving both the desktop Flutter client and LAN-connected waiter/kitchen devices.

```mermaid
flowchart TB
    subgraph Clients["Client Layer (Localhost + LAN)"]
        Desktop["Flutter Desktop App\n(Linux / Windows)\nRiverpod + GoRouter + Dio + Socket.IO"]
        WaiterLAN["LAN Waiter / KDS Devices\n(REST + Socket.IO)"]
    end

    subgraph Backend["Node.js + TypeScript Backend (:3001)"]
        API["Fastify HTTP API\nZod Validation + JWT Auth + RBAC"]
        Realtime["Socket.IO Server\nAuthenticated Branch Rooms"]
        Services["Domain Services\nSetup · POS/Orders · KOT · Billing ·\nMenu · Printers · Waiters · Reports · Sync"]
        PrintWorker["Persistent Print Queue Worker\nUSB / OS Spooler + ESC/POS TCP 9100"]
        Schedulers["Background Timers\nTable Hold Expiry · Reservation Auto-Release ·\nSync Retry/Catchup Sweeps"]
        Repo["SQLite Repositories\nTransactional Unit-of-Work"]
    end

    subgraph Storage["Persistence & Peripherals"]
        DB[("SQLite Database\nWAL Mode + Foreign Keys\nInteger Paise + Versioned Migrations")]
        USB["USB / OS Printers"]
        LANPrinters["Network ESC/POS Printers (:9100)"]
        Cloud["Optional Future Cloud Sync\n(Idempotent Push / Pull)"]
    end

    Desktop <-->|"HTTP + Socket.IO\n127.0.0.1:3001"| API
    Desktop <-->|"Real-time Events"| Realtime
    WaiterLAN <-->|"HTTP + Socket.IO\nLAN_IP:3001"| API
    WaiterLAN <-->|"Real-time Events"| Realtime

    API --> Services
    Services --> Repo
    Services --> Realtime
    Services --> PrintWorker
    Schedulers --> Services
    Repo --> DB
    PrintWorker --> DB
    PrintWorker --> USB
    PrintWorker --> LANPrinters
    Schedulers -.->|"Optional when online"| Cloud
```

---

## 2. Backend Module Layout (`backend/src/`)

- `config/`: Environment parsing (`PORT`, `HOST`, `DB_PATH`, `JWT_SECRET`, `CLOUD_DATABASE_URL`, `LOG_LEVEL`), LAN IP discovery.
- `db/`: SQLite connection (`better-sqlite3`, `PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, `PRAGMA busy_timeout = 5000`), versioned SQL/TypeScript migration runner, transaction helper, backup/integrity check utilities.
- `common/`: Typed errors (`AppError`, `ValidationError`, `ConflictError`, `ForbiddenError`, `NotFoundError`), IST business-date utilities (`Asia/Kolkata`), paise math & rounding helpers, audit logger, sync-queue enqueuer.
- `middleware/`: JWT & device-token authentication (`requireAuth`), role enforcement (`requireRole`), branch isolation.
- `modules/`:
  - `auth/`: Desk login (username + password), waiter PIN login, QR pairing token generation & single-use redemption, device management & revocation, `/auth/me`.
  - `setup/`: Atomic first-time branch + settings + receptionist + sections + tables + sequences initialization (`POST /setup`).
  - `branches/`: Branch CRUD, branch settings, logo upload/preview, sample bill calculation, bill number preview, trading hours & extensions.
  - `floor/`: Sections, tables, bulk table generation, table hold/expiry, table merges & unmerges, order splits, reservations & auto-release.
  - `menu/`: Categories, dishes, portions, stock availability toggle, manual reordering, CSV/Excel-compatible import preview & execution with row-level error reporting, template download.
  - `orders/`: Order creation, line addition/editing/cancellation, discount application, waste recording, KOT firing & round tracking, active KOT feed.
  - `billing/`: Bill calculation engine, saved drafts vs issued GST invoices, atomic sequence allocation, cash/card/UPI payments, waiter marked-paid vs receptionist settlement, voids, refunds & credit notes.
  - `printing/`: USB/OS printer discovery (Linux `lpstat`/`lsusb` & Windows PowerShell/WMI), TCP 9100 network connection probing, ESC/POS payload builder (58mm/76mm/80mm), category & section printer routing, persistent `print_jobs` queue worker with backoff (2s, 8s, max 3 attempts) and manual retry/reprint.
  - `reports/`: Sales summary, dish performance, bills ledger, waste report, CSV exports, daily sales aggregate rebuild, archived periods.
  - `sync/`: `sync_queue` + `sync_state`, entity versioning, retry/catchup sweeps, cloud-disabled graceful offline mode.
- `realtime/`: Socket.IO server with JWT/device handshake, room scoping (`branch:<id>`), and typed event broadcasts.

---

## 3. Frontend Module Layout (`frontend/lib/`)

- `core/`:
  - `theme/`: CampBee Design System (`AppColors`, `AppTypography`, `AppSpacing`, Material 3 `ThemeData`).
  - `network/`: `Dio` client with base URL switching (`127.0.0.1:3001` or LAN host), auth interceptor, typed API error mapper, Socket.IO connection manager.
  - `router/`: `GoRouter` routes (`/setup`, `/login`, `/pos`, `/kds`, `/menu`, `/waiters`, `/printers`, `/settings`, `/reports`) with auth + setup guards.
  - `widgets/`: Reusable shell (`AppShell`), status badges, search bars, confirmation dialogs, loading/empty/error states, toast notifications.
- `features/`:
  - `setup/`: 2-step onboarding wizard + split-screen branding.
  - `auth/`: Receptionist/Admin login & session lock/switch.
  - `pos/`: Floor grid + Section/Table CRUD + inline Order Drawer / Split-Pane POS + KOT firing + Merge/Split/Hold + Reservations modal + Billing & Settlement modal.
  - `kds/`: Live Kitchen Display Screen with pending/completed KOT filtering and reprint.
  - `menu/`: Category manager, Dish & Portion CRUD, availability toggles, CSV import wizard with preview & row errors.
  - `waiters/`: Waiter cards, Add/Edit/Reset PIN, QR pairing dialog, paired device revocation.
  - `printers/`: USB/Auto-detect & Network tabs, Category/Section printer assignment, live Print Queue panel with retry/reprint.
  - `settings/`: Branch settings, logo upload, paper width, accounting day rollover, trading hours, bill numbering builder, live specimen thermal receipt preview, sticky unsaved-changes bar.
  - `reports/`: Sales, Waste, Bills tabs, date & service-type filters, dish search, CSV export, Period Archive dialog.

---

## 4. Real-Time & Offline Strategy

1. **Zero Internet Dependency**: All auth, POS, KOT, billing, printing, and reporting run locally on SQLite + Fastify + Socket.IO.
2. **Eventual Consistency**: Domain mutations append to `sync_queue` inside the **same SQLite transaction** as the business write.
3. **Live LAN Sync**: After commit, the backend emits Socket.IO events (`table:status_changed`, `order:created`, `order:updated`, `kot:fired`, `kot:print_result`, `bill:generated`, `bill:settled`, `menu:changed`, `settings:changed`, etc.) so desktop and waiter devices stay synchronized in real time.
4. **Print Resilience**: KOT/bill print jobs are persisted in `print_jobs`. If a printer is offline, the financial/order transaction still succeeds and the job enters `FAILED` / `REPRINT_NEEDED` after 3 attempts for manual retry without data loss.
