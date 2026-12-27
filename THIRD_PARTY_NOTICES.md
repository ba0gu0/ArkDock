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
| **marked** (v18.4.4) | MIT | https://github.com/markedjs/marked |
| **DOMPurify** (v3.5.2) | Apache-2.0 OR MPL-2.0 | https://github.com/cure53/DOMPurify |
| **highlight.js** (v11.13.0) | BSD-3-Clause | https://github.com/highlightjs/highlight.js |

## Mobile Client (HarmonyOS NEXT / OHPM)

| Component | Version | License | Upstream Repository |
| :--- | :--- | :--- | :--- |
| **@luvi/lv-markdown-in** | 3.4.7 | MIT | https://gitee.com/luvi/lv-markdown-in |
| **@luvi/html2md** (transitive) | 1.0.3 | MIT | https://gitee.com/luvi/html2md |
| **@cangjie-tpc/prism_hybrid** (transitive) | 1.2.6 | Apache-2.0 | https://gitcode.com/Cangjie-TPC/prism4cj |
| **@cangjie-tpc/formula_hybrid** (transitive) | 1.3.0 | MIT | https://gitcode.com/Cangjie-TPC/formula-ffi |

## Bundled Certificates & Native Mobile Libraries

- **`desktop/src-tauri/resources/toolchains/OpenHarmonyApplication.pem`**: Public OpenHarmony application signing root certificate from `openharmony/developtools_hapsigner` (Apache-2.0), used for local HAP signature verification and profile chain checks.
- **`mobile/entry/libs/arm64-v8a/libpoc1probe.so`**: Project-compiled HarmonyOS NEXT (`arm64-v8a`) NAPI library built from `mobile/native/probe` and `core/hapsigner`, statically linking OpenSSL 3.x, cJSON, zlib, and `hapsigntool_cpp` for on-device HAP resigning and loopback HDC communication.
- **OpenHarmony hdc** (Apache-2.0) is vendored directly in `desktop/src-tauri/vendor/hdc/`
  for macOS (`arm64`/`x86_64`), Windows (`x64`), and Linux (`x64`) with the SDK notices,
  and dynamically loads **libusb 1.0.28** (LGPL-2.1). Its full source archive, license, and
  replaceable library are staged automatically into `resources/hdc-runtime` at build time
  by `desktop/src-tauri/build.rs` and `scripts/build_native.mjs`.
