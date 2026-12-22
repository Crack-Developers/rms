# CampBee RMS — Development Roadmap & Design System

## 1. Visual Design System

### Color Tokens
- **Primary Navy**: `#111827` (Shell, dark panels)
- **Secondary Navy**: `#1B263B` (Toolbar, elevated dark surfaces)
- **Warm Gold**: `#D9A323` (Primary CTAs, active tabs, accent badges)
- **Gold Hover**: `#B8860B`
- **Main Background**: `#F4F6FA`
- **Surface White**: `#FFFFFF`
- **Text Primary**: `#202938`
- **Text Secondary**: `#687386`
- **Border**: `#E3E7ED`

### Table & Semantic Status Colors
- `AVAILABLE`: `#15803D` (bg `#ECFDF3`, border `#BBF7D0`)
- `OCCUPIED`: `#B45309` (bg `#FFFBEB`, border `#FDE68A`)
- `BILLING`: `#1D4ED8` (bg `#EFF6FF`, border `#BFDBFE`)
- `RESERVED`: `#6D28D9` (bg `#F5F3FF`, border `#DDD6FE`)
- `ON_HOLD`: `#B91C1C` (bg `#FEF2F2`, border `#FECACA`)

### Typography & Spacing
- Clean sans-serif hierarchy (Inter / Segoe UI / Noto Sans), tabular numerals (`fontFeatures: [FontFeature.tabularFigures()]`) for all ₹ currency figures, quantities, and bill summaries.
- Border radii: `8px` inputs/buttons, `12px` cards/dialogs. Subtle 1px borders (`#E3E7ED`) instead of heavy shadows.

---

## 2. Implementation Phases

| Phase | Scope | Key Deliverables |
|---|---|---|
| **0** | Investigation & Architecture | `docs/REFERENCE_ANALYSIS.md`, `ARCHITECTURE.md`, `DATABASE_DESIGN.md`, `API_CONTRACT.md`, `BUSINESS_RULES.md`, `DEVELOPMENT_ROADMAP.md` |
| **1** | Foundation | Monorepo (`backend/`, `frontend/`, `database/`, `scripts/`), SQLite WAL + migrations, Pino, Zod, JWT/bcrypt, Fastify server, Flutter shell + design system |
| **2** | First-Time Setup | Transactional `POST /setup`, 2-step Flutter onboarding wizard, persistent restart verification |
| **3** | POS & Floor Management | Sections/Tables CRUD, Hold/Expiry, Merges/Unmerges, Splits, Reservations + seating, Order management |
| **4** | Menu Management | Categories, Dishes, Portions, Stock toggles, Reorder, CSV import preview + execution with row errors |
| **5** | KOT & Kitchen Ops | Printer routing, round tracking, idempotent fire, Kitchen Display Screen (KDS), waste on fired cancellation |
| **6** | Billing & Payments | Paise GST engine, saved drafts vs issued numbers, split tenders, waiter paid vs receptionist settle, voids & refunds |
| **7** | Printers & Queue | Linux/Windows USB printer discovery, LAN TCP 9100 ESC/POS, persistent print queue with 2s/8s retry & manual reprint |
| **8** | Waiters & QR Pairing | Waiter accounts, PIN reset, 10-min single-use QR pairing tokens, device revocation |
| **9** | Settings & Reporting | Branch/bill settings, logo upload, live 58/76/80mm sample receipt, trading hours, Sales/Waste/Bills reports, CSV export, period archive |
| **10** | LAN & Sync | Socket.IO live events, `state:resync`, `sync_queue` / `sync_state`, offline continuity |
| **11** | QA & Tests | Unit tests (tax, business date, numbering), API integration tests, DB transaction tests, E2E workflows A–I |
| **12** | Packaging | Linux desktop release bundle, Windows cross-build/packaging scripts, `README.md` & deployment guide |
