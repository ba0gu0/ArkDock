# Third-Party Notices

ArkDock incorporates or links against the following open-source software components and public certificates. Each component remains subject to its respective license terms.

## C / C++ Core & HAP Resigning Engine

| Component | Version / Pin | License | Upstream Repository |
| :--- | :--- | :--- | :--- |
| **OpenHarmony `developtools_hapsigner`** (`hapsigntool_cpp`) | Commit `24ef0c843d94f68d16975cac42e377f31def48c6` | Apache-2.0 | https://github.com/openharmony/developtools_hapsigner |
| **OpenSSL** | 3.x | Apache-2.0 | https://github.com/openssl/openssl |
| **cJSON** | v1.7.18 | MIT | https://github.com/DaveGamble/cJSON |
| **zlib** (+ `contrib/minizip`) | 1.3.1 | Zlib | https://github.com/madler/zlib |

## Desktop Client (Tauri v2 / Rust / Frontend)

| Component | License | Upstream Repository |
| :--- | :--- | :--- |
| **Tauri** (`tauri`, `tauri-build`, `tauri-plugin-updater`, `tauri-plugin-process`) | MIT OR Apache-2.0 | https://github.com/tauri-apps/tauri |
| **Hyper** (`hyper`, `hyper-util`, `http-body-util`, `bytes`) | MIT | https://github.com/hyperium/hyper |
| **Tokio** | MIT | https://github.com/tokio-rs/tokio |
| **rusqlite** (with bundled **SQLite**) | MIT (SQLite: Public Domain) | https://github.com/rusqlite/rusqlite |
| **serde** / **serde_json** | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
| **if-addrs** | MIT OR Apache-2.0 | https://github.com/messense/if-addrs |
| **Vite** | MIT | https://github.com/vitejs/vite |

## Bundled Certificates & Native Mobile Libraries

- **`desktop/src-tauri/resources/toolchains/OpenHarmonyApplication.pem`**: Public OpenHarmony application signing root certificate from `openharmony/developtools_hapsigner` (Apache-2.0), used for local HAP signature verification and profile chain checks.
- **`mobile/entry/libs/arm64-v8a/libpoc1probe.so`**: Project-compiled HarmonyOS NEXT (`arm64-v8a`) NAPI library built from `poc/poc1-hdc-connect/entry/src/main/cpp` and `poc/poc2-hap-resigner`, statically linking OpenSSL 3.x, cJSON, zlib, and `hapsigntool_cpp` for on-device HAP resigning and loopback HDC communication.
- **OpenHarmony hdc** (Apache-2.0) is bundled with the SDK notices and dynamically loads
  **libusb 1.0.28** (LGPL-2.1). Its full source, license and replaceable library are in
  `resources/hdc-runtime`. Packaging commands are in `scripts/prepare_hdc.sh`.
