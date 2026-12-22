# Campee Waiter — Complete System & Application Architecture

## 1. End-to-End LAN Topology (`Campee RMS` + `Campee Waiter`)

```mermaid
flowchart LR
  subgraph Phone["Waiter Android Device (Campee Waiter APK)"]
    UI["Flutter UI (Riverpod)"]
    Guard["WifiGuard (Wi-Fi Only + LanDiscovery)"]
    Net["BackendClient (Dio REST + Socket.IO /branch)"]
    Store["SecurePairingStore + LocalCacheStore"]
    UI --> Guard
    UI --> Net
    UI --> Store
    Guard --> Net
  end

  subgraph Desk["Front Desk Windows PC (Campee RMS)"]
    POS["campee_rms.exe (Desktop POS)"]
    API["campee-backend.exe (Fastify + Socket.IO :3001)"]
    DB[("SQLite (WAL + Transactions)")]
    Print["PrintWorker (500ms queue)"]
    KOT["ESC/POS Kitchen & Bill Printers (USB / LAN :9100)"]
    POS <-->|"http://127.0.0.1:3001"| API
    API <--> DB
    API --> Print
    Print --> KOT
  end

  Net <-->|"Restaurant Wi-Fi LAN (HTTP + WebSocket :3001)"| API
```

---

## 2. Mobile Application Layers (`lib/`)

```text
lib/
├── main.dart                                 # App root, LiveBannerHost, WidgetsBindingObserver, _SessionGate
├── core/
│   ├── config/backend_config.dart            # Port 3001, /branch namespace, timeouts, BackendException hierarchy
│   ├── providers.dart                        # Riverpod DI providers (WifiGuard, Stores, LanDiscovery, BackendClient, Repos)
│   ├── network/
│   │   ├── wifi_guard.dart                   # Wi-Fi-only policy + LanDiscoveryService (/health + /branches /24 sweep)
│   │   └── backend_client.dart               # Dio REST interceptor + Socket.IO /branch client & event multiplexer
│   ├── storage/secure_store.dart             # Encrypted StoredPairing (flutter_secure_storage) + LocalCacheStore
│   ├── theme/app_theme.dart                  # CampeePalette (#101827 navy, #D49A00 gold, semantic status colors)
│   └── utils/formatters.dart                 # Integer paise -> INR (₹), IST time & elapsed formatters
└── features/
    ├── auth/
    │   ├── data/auth_models.dart             # PairingPayload, WaiterUser, BranchInfo, AuthSessionResult
    │   ├── data/auth_repository.dart         # /auth/pair, /auth/device, /auth/login/pin, /auth/me, /auth/logout, /branches
    │   ├── session_controller.dart           # State machine: bootstrap, QR auto-discovery, device/PIN auth, sign-out/revoke
    │   ├── login_screen.dart                 # Waiter username + 4–6 digit PIN login (post-signout or PIN-only mode)
    │   └── offline_screen.dart               # Waiting for restaurant WiFi & Connection failed recovery screen
    ├── pairing/
    │   ├── pairing_screen.dart               # Zero-IP QR onboarding card + live Wi-Fi status badge
    │   └── qr_scan_sheet.dart                # mobile_scanner camera view + torch + PairingPayload.parse validation
    ├── shell/waiter_shell.dart               # Responsive 3-tab shell (Tables, Orders & KOTs, Settings)
    ├── floor/floor_screen.dart               # Section filter (SHOW ALL SECTIONS), search, live status tiles, long-press party
    ├── order/
    │   ├── active_orders_screen.dart         # ACTIVE ORDERS + ACTIVE KOTS (/kots/active) live monitor
    │   ├── order_screen.dart                 # Menu + CURRENT KOT CART + SENT TO KOT + Hold toggle + Bill panel + FireBar
    │   ├── party_dialogs.dart                # Multi-party selector (WHICH PARTY / NEW PARTY) & OpenOrderSheet
    │   ├── bill_dialogs.dart                 # Whole-order cancel, line waste reason sheet, and bill void dialog
    │   └── bill_action_sheets.dart           # Draft/Print/Reprint, Take Payment (CASH/UPI/CARD + mark paid), Refund sheets
    ├── service/
    │   ├── data/service_models.dart          # FloorGroup, FloorTable, MenuDish, OrderRecord, KotTicket, BillRecord
    │   ├── data/service_repository.dart      # Typed REST calls for floor, hold, menu, orders, KOT, and billing
    │   ├── floor_controller.dart             # Section/table state + cache hydration + Socket.IO auto-refresh
    │   ├── active_orders_controller.dart     # Live orders & /kots/active state
    │   └── order_controller.dart             # Active table order, menu search, lines, KOT firing, hold & bill operations
    └── diagnostics/
        ├── connection_indicator.dart         # AppBar connection pill + global Wi-Fi / printer failure banner
        └── settings_screen.dart              # SIGNED IN AS, YOUR BRANCH, BACKEND IP AND PORT, SIGN OUT, UNPAIR THIS PHONE
```

---

## 3. Session & Automatic Wi-Fi Connection State Machine

```mermaid
stateDiagram-v2
  [*] --> loading: App Launch / bootstrap()
  loading --> waitingWifi: Wi-Fi off or mobile-only
  waitingWifi --> loading: Wi-Fi resumes

  loading --> unpaired: No StoredPairing
  unpaired --> connecting: Scan QR -> PairingPayload.parse()

  loading --> connecting: StoredPairing exists
  connecting --> discovering: QR host or saved IP unreachable
  discovering --> connecting: /24 scan matches /branches branch_id
  discovering --> offline: Branch not found on Wi-Fi
  connecting --> offline: Timeout / unreachable

  connecting --> pairedSignedOut: No device_token or manual SIGN OUT
  pairedSignedOut --> authenticated: Waiter PIN login (/auth/login/pin)

  connecting --> authenticated: /auth/pair + /auth/device OK
  authenticated --> unpaired: auth:revoked / UNPAIR THIS PHONE
  authenticated --> pairedSignedOut: SIGN OUT (keeps branch pairing)
```

---

## 4. QR Pairing & Automatic Subnet Discovery Sequence

```mermaid
sequenceDiagram
  actor Waiter
  participant App as Campee Waiter (Phone)
  participant WiFi as WifiGuard + LanDiscovery
  participant POS as campee-backend.exe (:3001)

  Waiter->>App: Scan QR from Desktop Waiters & QR
  App->>App: PairingPayload.parse(raw) -> {v:1, host, port, branch_id, pair_token, user_id}
  App->>WiFi: checkNow() (ensure Wi-Fi transport active)
  App->>POS: GET http://<host>:3001/health & /branches
  alt host unreachable or wrong network interface
    App->>WiFi: detectLocalIpv4() (prioritize wlan*/wifi*)
    loop Concurrency 24 across /24 (.1..254, 400ms timeout)
      WiFi->>POS: GET /health + GET /branches -> verify branch_id
    end
    POS-->>App: Matched Desk IP on Restaurant Wi-Fi
  end
  App->>POS: POST /auth/pair {pair_token, user_id, device_name, device_fingerprint}
  POS-->>App: {device_token, device_id}
  App->>POS: POST /auth/device {device_token}
  POS-->>App: {token (JWT), user, branch}
  App->>App: Save StoredPairing in SecurePairingStore
  App->>POS: Socket.IO connect /branch -> emitWithAck("auth:device")
  POS-->>App: Authenticated -> WaiterShell (Tables)
```

---

## 5. Order, KOT Firing, Hold, Cancellation & Billing Data Flow

1. **Table Opening**: Tapping a vacant/single-party table calls `GET /orders?table_id=<id>&include_empty=true`. If no `OPEN`/`FIRED`/`BILLED` order exists, calls `POST /orders`. Multi-party tables open `WHICH PARTY` (`party_dialogs.dart`).
2. **Order Lines**:
   - **Unfired (`PENDING`, `kot_id == null`)**: `POST /orders/:id/lines`, `PATCH /order-lines/:id`, `DELETE /order-lines/:id`.
   - **Fire KOT (`SEND TO KOT`)**: `POST /orders/:id/fire` (`{ device_id }`) converts all `PENDING` lines into an atomic numbered `KOT-<N>` + `round_number`, returns top-level KOT JSON, and triggers backend `PrintWorker` ESC/POS printing. Any printer error broadcasts `kot:print_result` to show an immediate kitchen warning banner.
   - **Post-Fire Modifications**: `FIRED` lines require `POST /order-lines/:id/cancel` (`{ quantity, reason }`), creating `waste_events` atomically on the desktop DB.
3. **Table Hold**: `POST /tables/:id/hold` (`{ hold: boolean }`) toggles a 15-minute `ON_HOLD` lock, synced via `table:status_changed`.
4. **Billing & Restrictions**: Waiters load live bills via `GET /bills?order_id=<id>`, raise saved drafts or tax invoices (`POST /bills` with optional `save` or `waiter_marked_paid`), send receipt print jobs (`POST /bills/:id/print`), or record collections (`POST /bills/:id/settle`, `void`, `refund` subject to backend audit attribution & permissions). Waiters are blocked from cancelling `BILLED` orders and have no discount/admin controls.
