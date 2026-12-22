# CampeeWaiter-1.0.0.apk Reconstruction Audit

## 1. Inspected Sources
- **Reference APK**: `C:\Users\LENOVO\Downloads\CampeeWaiter-1.0.0.apk` (`com.campee.campee_waiter`, `minSdk 24`, `targetSdk 36`, version `1.0.0`)
  - Dart AOT symbols & `.rodata` string pool (`lib/arm64-v8a/libapp.so`)
  - Bundled asset: `assets/flutter_assets/assets/images/logo.png`
  - Package dependencies (`NOTICES.Z` + snapshot package roots)
- **Backend Documentation & Executable**:
  - `C:\Users\LENOVO\Desktop\Campee RMS\PROJECT_AUDIT\04_API_DOCUMENTATION.md`
  - `C:\Users\LENOVO\Desktop\Campee RMS\PROJECT_AUDIT\07_DESKTOP_AND_NETWORK.md`
  - `C:\Users\LENOVO\Desktop\Campee RMS\backend\campee-backend.exe`

## 2. Original APK Architecture (`package:campee_waiter`)
Extracted Dart files from `libapp.so`:
- `core/config/backend_config.dart`
- `core/network/backend_client.dart`
- `core/providers.dart`
- `core/storage/secure_store.dart`
- `core/theme/app_theme.dart`
- `features/auth/`: `data/auth_models.dart`, `data/auth_repository.dart`, `login_screen.dart`, `offline_screen.dart`, `session_controller.dart`
- `features/pairing/`: `pairing_screen.dart`, `qr_scan_sheet.dart`
- `features/shell/`: `waiter_shell.dart`
- `features/diagnostics/`: `connection_indicator.dart`, `settings_screen.dart`
- `features/floor/`: `floor_screen.dart`
- `features/order/`: `active_orders_screen.dart`, `order_screen.dart`, `party_dialogs.dart`, `bill_action_sheets.dart`, `bill_dialogs.dart`
- `features/service/`: `data/service_models.dart`, `data/service_repository.dart`, `floor_controller.dart`, `order_controller.dart`, `active_orders_controller.dart`

## 3. Missing, Broken, or Incomplete Features Identified vs Previous Draft
1. **Waiter PIN Login & Sign-Out Separation**: Missing `LoginScreen` (`POST /auth/login/pin`), PIN visibility toggle, branch selector, and distinction between `SIGN OUT` (keeps phone paired to branch for next waiter's PIN) vs `UNPAIR THIS PHONE` (clears branch and device token).
2. **Manual Backend IP & Port Entry on Pairing Screen**: Missing `"OR ENTER THE ADDRESS"` + `"TEST CONNECTION"` -> `"CONTINUE TO SIGN IN"` fallback alongside QR scanning.
3. **Original 3-Tab `WaiterShell` Navigation**: Previous draft used a 4-tab bar with a standalone Menu tab. Original APK uses 3 tabs: **Tables** (`FloorScreen`), **Orders & KOTs** (`ActiveOrdersScreen` combining `ACTIVE ORDERS` + `ACTIVE KOTS` from `/kots/active`), and **Settings** (`SettingsScreen`).
4. **Table Hold (`POST /tables/:id/hold`)**: Missing hold/release toggle in `OrderScreen` (`{ hold: boolean }`).
5. **Multi-Party Table Dialogs (`party_dialogs.dart`)**: Missing `_OpenOrderSheet` / `showPartyPicker` ("One bill for this table" vs "Two strangers at one table order and pay separately (FR-TBL-7)", optional `party_label`).
6. **Whole-Order Cancel & Waste Reason Sheet (`bill_dialogs.dart` / `_CancelOrderSheet`)**: Missing `POST /orders/:id/cancel` when whole order is cancelled, plus distinction between unfired orders ("Nothing has gone to the kitchen yet"), fired waste warning, and billed block ("A billed order is voided or refunded at the desk, not cancelled").
7. **Full In-Order Bill Panel & Action Sheets (`bill_action_sheets.dart`)**: Missing `GET /bills?order_id=<id>`, `POST /bills` (draft/save & waiter_marked_paid), `POST /bills/:id/print` (issue/reprint + printer error handling), `POST /bills/:id/settle` (`HOW DID THEY PAY?`), `POST /bills/:id/void`, and `POST /bills/:id/refund`.
8. **Brand Identity**: Missing original `assets/images/logo.png` emblem and `com.campee.campee_waiter` Android application ID (`minSdk 24`).
