# CampBee RMS

Local-first, offline-capable Restaurant Management System built with **Flutter Desktop** (Linux & Windows), **Node.js + TypeScript + Fastify**, **SQLite (WAL)**, and **Socket.IO**.

## Architecture & Modules

- **Setup & Onboarding**: Two-step branch, floor-mode, section, and bulk table generation (`POST /setup`).
- **Point of Sale (POS)**: Real-time floor grid, section/table management, holds with automatic expiry, table merges & unmerges, order line splits, reservations with transactional seating, and an integrated split-pane order & menu workspace.
- **Kitchen Order Tickets (KOT) & KDS**: Multi-round KOT firing, category/section/dish printer routing, persistent print queue, and live Kitchen Display Screen (`/kds`).
- **Billing & Payments**: Integer-paise GST calculation (exclusive & inclusive), pro-rata discount apportionment, ±50p rounding, saved drafts (no GST bill number consumed), atomic period-based bill numbering (`DAILY`, `MONTHLY`, `FINANCIAL_YEAR`, `CALENDAR_YEAR`, `NONE`), split payments (Cash/UPI/Card), waiter-marked paid vs receptionist settlement, bill voids, refunds & credit notes.
- **Menu Management**: Manual-order categories, dishes with multiple portions, stock availability toggles, CSV import validation preview with row-level errors, and transactional import.
- **Printer Management**: Cross-platform USB/CUPS/Windows printer discovery, TCP `:9100` LAN ESC/POS printing, role routing (`KOT_ONLY`, `RECEIPT_ONLY`, `KOT_AND_BILL`), and persistent queue with automatic retry (2s / 8s backoff, max 3 attempts) and manual retry.
- **Waiters & QR**: PIN-hashed waiter accounts, 10-minute single-use QR pairing tokens, device tracking, and instant device revocation.
- **Settings & Reporting**: Branch & thermal bill customization (`58mm`/`76mm`/`80mm`), live specimen receipt preview, business-day rollover (`03:00` IST), Sales/Waste/Bills reports, CSV exports, and period archiving.

## Directory Layout

- `backend/` — Node.js + TypeScript Fastify server, Socket.IO hub, SQLite repositories, print worker
- `frontend/` — Flutter desktop application (Linux & Windows)
- `database/migrations/` — Versioned SQLite SQL migrations (`001_initial_schema.sql`)
- `docs/` — Phase 0 investigation, architecture, database design, API contract, business rules, roadmap
- `scripts/` — Build & startup scripts for Linux and Windows

## Local Development

### 1. Start Backend
```bash
cd backend
cp ../.env.example .env
npm install
npm run dev
```
The server listens on `http://127.0.0.1:3001` and your active LAN IPv4 address (`http://<LAN_IP>:3001`).

### 2. Run Flutter Desktop (Linux)
```bash
cd frontend
flutter pub get
flutter run -d linux
```

### 3. Run Automated Tests
```bash
cd backend && npm test
cd frontend && flutter test
```

## Production Packaging

- **Linux**: `./scripts/build-linux.sh` -> outputs bundle in `frontend/build/linux/x64/release/bundle/`
- **Windows** (run in PowerShell on Windows): `.\scripts\build-windows.ps1` -> outputs bundle in `frontend\build\windows\x64\runner\Release\`
