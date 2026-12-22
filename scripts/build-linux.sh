#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> Building CampBee RMS Backend"
cd "$ROOT_DIR/backend"
npm ci
npm run build
npm test

echo "==> Building CampBee RMS Flutter Linux Release"
cd "$ROOT_DIR/frontend"
flutter pub get
flutter test

# Support Ubuntu 26.04 GCC-15 libstdc++ headers and libs if clang++ cannot auto-locate them
if [ -d "/usr/include/c++/15" ]; then
  export CXXFLAGS="-isystem /usr/include/c++/15 -isystem /usr/include/x86_64-linux-gnu/c++/15 ${CXXFLAGS:-}"
fi
if [ -d "/usr/lib/gcc/x86_64-linux-gnu/15" ]; then
  export LDFLAGS="-L/usr/lib/gcc/x86_64-linux-gnu/15 ${LDFLAGS:-}"
fi

flutter build linux --release
echo "Linux bundle ready at: $ROOT_DIR/frontend/build/linux/x64/release/bundle"
