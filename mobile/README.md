# Campee Waiter

Rebuilt Flutter Android Waiter Application for **Campee RMS** (`com.campee.campee_waiter`), reconstructed from `CampeeWaiter-1.0.0.apk` and verified against `C:\Users\LENOVO\Desktop\Campee RMS` (`campee-backend.exe`, `04_API_DOCUMENTATION.md`, `07_DESKTOP_AND_NETWORK.md`).

## Reconstructed Modules & Workflows

- **Wi-Fi-Only Operation & Subnet Recovery**:
  - Enforces Wi-Fi connectivity on all HTTP & Socket.IO calls; blocks mobile data and disconnected states with `"Waiting for restaurant WiFi"` (`OfflineScreen` + live banner).
  - Automatically checks `/health` and `/branches` on launch; if desktop IP changed, probes the phone's `/24` Wi-Fi subnet (`400ms` timeout, concurrency `24`, port `3001`) and verifies `branch_id` before reconnecting.
- **QR Pairing, Manual Address Entry & Waiter PIN Login**:
  - Scans `CampeeWaiter` pairing QR payloads (`POST /auth/pair` → `POST /auth/device`) using `mobile_scanner` and stores credentials in `flutter_secure_storage`.
  - Supports entering `BACKEND IP AND PORT` manually (`TEST CONNECTION` → `CONTINUE TO SIGN IN`) and switching waiters via `SIGN OUT` + `LoginScreen` (`POST /auth/login/pin`) while keeping the phone paired to the branch.
- **3-Tab Waiter Shell (`WaiterShell`)**:
  - **Tables (`FloorScreen`)**: Section filter (`SHOW ALL SECTIONS`), table search, live status cards, hold timer, and multi-party picker (`WHICH PARTY`, `NEW PARTY`).
  - **Orders & KOTs (`ActiveOrdersScreen`)**: Live `ACTIVE ORDERS` + `ACTIVE KOTS` (`/kots/active`).
  - **Settings (`SettingsScreen`)**: Waiter profile (`SIGNED IN AS`), branch (`YOUR BRANCH`), `BACKEND IP AND PORT`, `SIGN OUT`, and `UNPAIR THIS PHONE`.
- **Order Taking, KOT, Hold, Cancel & Billing (`OrderScreen`)**:
  - Category & search menu browsing, dish portions & notes (`Add note` / `Edit note`), `CURRENT KOT CART`, `SEND TO KOT` (`POST /orders/:id/fire`), `Hold` toggle (`POST /tables/:id/hold`), line/order cancellation (`DELETE /order-lines/:id`, `POST /order-lines/:id/cancel` with waste reason, `POST /orders/:id/cancel`), and bill actions (`POST /bills`, `POST /bills/:id/print`, `POST /bills/:id/settle`, `POST /bills/:id/void`, `POST /bills/:id/refund`).
- **Real-Time Sync (`/branch`)**:
  - Subscribes to `table:status_changed`, `order:created`, `order:updated`, `kot:fired`, `kot:print_result`, `bill:*`, `menu:changed`, `stock:changed`, `layout:changed`, and `auth:revoked`.

## Testing & Verification

```bash
cd "C:\Users\LENOVO\Desktop\Campee Waiter"
flutter pub get
flutter analyze --no-fatal-infos
flutter test
```

## Build & Installation

```bash
flutter build apk --release
```

Output APK: `build/app/outputs/flutter-apk/app-release.apk`

Install onto an Android phone connected to the restaurant Wi-Fi via USB ADB (`adb install -r build/app/outputs/flutter-apk/app-release.apk`) or copy the APK file directly. Ensure port `3001` is open on the desktop POS firewall.
