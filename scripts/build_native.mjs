#!/usr/bin/env bun
/**
 * Cross-platform native C++ & vendored HDC builder for ArkDock Desktop.
 * Zero external npm packages required — uses system CMake + C++ toolchain and
 * stages the matching vendored hdc runtime directly from desktop/src-tauri/vendor/hdc/.
 *
 * Usage:
 *   bun scripts/build_native.mjs [--component=all|core|hapsigner|hdc] [--profile=release|debug] [--target=<triple>]
 */

import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(fileURLToPath(new URL("..", import.meta.url)));
const TAURI_DIR = join(ROOT, "desktop", "src-tauri");

function parseArgs(argv) {
  let component = "all";
  let profile = "release";
  let target = process.env.ARKDOCK_TARGET_TRIPLE || "";
  let staticOpenssl = process.env.ARKDOCK_STATIC_OPENSSL === "1";

  for (const arg of argv) {
    if (arg.startsWith("--component=")) component = arg.slice("--component=".length);
    else if (arg.startsWith("--profile=")) profile = arg.slice("--profile=".length);
    else if (arg.startsWith("--target=")) target = arg.slice("--target=".length);
    else if (arg === "--static-openssl") staticOpenssl = true;
  }
  return { component, profile, target, staticOpenssl };
}

function detectHostTriple() {
  const res = spawnSync("rustc", ["-vV"], { encoding: "utf8" });
  if (res.status === 0 && res.stdout) {
    const m = res.stdout.match(/^host:\s*(\S+)/m);
    if (m) return m[1];
  }
  if (process.platform === "darwin") {
    return process.arch === "arm64" ? "aarch64-apple-darwin" : "x86_64-apple-darwin";
  }
  if (process.platform === "win32") return "x86_64-pc-windows-msvc";
  if (process.platform === "linux") return "x86_64-unknown-linux-gnu";
  throw new Error(`Unsupported host platform: ${process.platform}/${process.arch}`);
}

function run(cmd, args, opts = {}) {
  console.log(`[build_native] $ ${cmd} ${args.join(" ")}`);
  const res = spawnSync(cmd, args, { stdio: "inherit", ...opts });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    throw new Error(`Command failed (exit=${res.status}): ${cmd} ${args.join(" ")}`);
  }
}

function resolveOpenSslRoot(target) {
  if (process.env.OPENSSL_ROOT_DIR && process.env.OPENSSL_ROOT_DIR.trim()) {
    return process.env.OPENSSL_ROOT_DIR.trim();
  }
  if (target.includes("apple-darwin")) {
    const candidates = target.startsWith("x86_64")
      ? ["/usr/local/opt/openssl@3", "/opt/homebrew/opt/openssl@3"]
      : ["/opt/homebrew/opt/openssl@3", "/usr/local/opt/openssl@3"];
    return candidates.find((p) => existsSync(join(p, "include", "openssl", "evp.h"))) || "";
  }
  return "";
}

function normPath(p) {
  return p.replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase();
}

function ensureCleanCacheIfSourceMoved(buildDir, expectedSrcDir) {
  const cacheFile = join(buildDir, "CMakeCache.txt");
  if (!existsSync(cacheFile)) return;
  const text = readFileSync(cacheFile, "utf8");
  const expected = normPath(expectedSrcDir);
  const ok = text.split(/\r?\n/).some((line) => {
    const prefix = "CMAKE_HOME_DIRECTORY:INTERNAL=";
    return line.startsWith(prefix) && normPath(line.slice(prefix.length)) === expected;
  });
  if (!ok) {
    rmSync(cacheFile, { force: true });
    rmSync(join(buildDir, "CMakeFiles"), { recursive: true, force: true });
  }
}

function copyIfChanged(src, dst, executable = false) {
  mkdirSync(resolve(dst, ".."), { recursive: true });
  let needCopy = true;
  if (existsSync(dst)) {
    const s1 = statSync(src);
    const s2 = statSync(dst);
    if (s1.size === s2.size && s1.mtimeMs <= s2.mtimeMs) needCopy = false;
  }
  if (needCopy) copyFileSync(src, dst);
  if (executable && process.platform !== "win32") chmodSync(dst, 0o755);
}

function findBuiltBin(buildDir, binName, cfg) {
  const candidates = [
    join(buildDir, binName),
    join(buildDir, cfg, binName),
    join(buildDir, "Release", binName),
    join(buildDir, "Debug", binName),
  ];
  const found = candidates.find((p) => existsSync(p));
  if (!found) throw new Error(`Built binary ${binName} not found in ${buildDir}`);
  return found;
}

function buildCoreCli(target, cfg, staticOpenssl) {
  const srcDir = join(ROOT, "core");
  const buildDir = join(TAURI_DIR, "target", "cmake-core", target);
  const isWindows = target.includes("windows");
  const exeSuffix = isWindows ? ".exe" : "";
  const opensslRoot = resolveOpenSslRoot(target);

  ensureCleanCacheIfSourceMoved(buildDir, srcDir);
  const args = [
    "-S", srcDir,
    "-B", buildDir,
    `-DCMAKE_BUILD_TYPE=${cfg}`,
    "-DARKDOCK_BUILD_TESTS=OFF",
    "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
  ];
  if (staticOpenssl) args.push("-DOPENSSL_USE_STATIC_LIBS=TRUE");
  if (target.startsWith("aarch64-apple-darwin")) args.push("-DCMAKE_OSX_ARCHITECTURES=arm64");
  else if (target.startsWith("x86_64-apple-darwin")) args.push("-DCMAKE_OSX_ARCHITECTURES=x86_64");
  else if (isWindows) args.push("-A", "x64");
  if (opensslRoot) args.push(`-DOPENSSL_ROOT_DIR=${opensslRoot}`);

  run("cmake", args);
  const buildArgs = ["--build", buildDir, "--target", "arkdock_core_cli", "--parallel"];
  if (isWindows) buildArgs.push("--config", cfg);
  run("cmake", buildArgs);

  const built = findBuiltBin(buildDir, `arkdock_core_cli${exeSuffix}`, cfg);
  const dst = join(TAURI_DIR, "binaries", `arkdock-core-cli-${target}${exeSuffix}`);
  copyIfChanged(built, dst, !isWindows);
  console.log(`[build_native] Core CLI ready: ${dst}`);
}

function buildHapsigner(target, cfg, staticOpenssl) {
  const srcDir = join(ROOT, "core", "hapsigner");
  const buildDir = join(TAURI_DIR, "target", "cmake-hapsigner", target);
  const isWindows = target.includes("windows");
  const exeSuffix = isWindows ? ".exe" : "";
  const opensslRoot = resolveOpenSslRoot(target);

  ensureCleanCacheIfSourceMoved(buildDir, srcDir);
  const args = [
    "-S", srcDir,
    "-B", buildDir,
    `-DCMAKE_BUILD_TYPE=${cfg}`,
    "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
  ];
  if (staticOpenssl) args.push("-DARKDOCK_STATIC_OPENSSL=ON");
  if (target.startsWith("aarch64-apple-darwin")) args.push("-DCMAKE_OSX_ARCHITECTURES=arm64");
  else if (target.startsWith("x86_64-apple-darwin")) args.push("-DCMAKE_OSX_ARCHITECTURES=x86_64");
  else if (isWindows) args.push("-A", "x64");
  else if (target.includes("linux") && spawnSync("which", ["clang++"]).status === 0) {
    args.push("-DCMAKE_C_COMPILER=clang", "-DCMAKE_CXX_COMPILER=clang++");
  }
  if (opensslRoot) args.push(`-DOPENSSL_ROOT_DIR=${opensslRoot}`);

  run("cmake", args);
  const buildArgs = ["--build", buildDir, "--target", "arkdock-hapsigner", "--parallel"];
  if (isWindows) buildArgs.push("--config", cfg);
  run("cmake", buildArgs);

  const built = findBuiltBin(buildDir, `arkdock-hapsigner${exeSuffix}`, cfg);
  const dst = join(TAURI_DIR, "binaries", `arkdock-hapsigner-${target}${exeSuffix}`);
  copyIfChanged(built, dst, !isWindows);
  console.log(`[build_native] Hapsigner ready: ${dst}`);
}

function stageHdc(target) {
  const vendorRoot = join(TAURI_DIR, "vendor", "hdc");
  const targetDir = join(vendorRoot, target);
  const commonDir = join(vendorRoot, "common");
  const dstDir = join(TAURI_DIR, "resources", "hdc-runtime");

  if (!existsSync(targetDir)) {
    throw new Error(`Missing vendored HDC directory for target ${target}: ${targetDir}`);
  }
  const isWindows = target.includes("windows");
  const isLinux = target.includes("linux");
  const exeName = isWindows ? "hdc.exe" : "hdc";
  const libName = isWindows ? "libusb_shared.dll" : target.includes("darwin") ? "libusb_shared.dylib" : "libusb_shared.so";

  const noticeSrc = existsSync(join(targetDir, "NOTICE.txt"))
    ? join(targetDir, "NOTICE.txt")
    : join(commonDir, "NOTICE.txt");
  const files = [
    [join(targetDir, exeName), exeName, !isWindows],
    [join(targetDir, libName), libName, false],
    [noticeSrc, "NOTICE.txt", false],
    [join(commonDir, "libusb-1.0.28.tar.gz"), "libusb-1.0.28.tar.gz", false],
    [join(commonDir, "libusb-LICENSE.txt"), "libusb-LICENSE.txt", false],
  ];

  mkdirSync(dstDir, { recursive: true });
  const expectedNames = new Set(files.map(([, name]) => name));
  for (const existing of readdirSync(dstDir)) {
    if (!expectedNames.has(existing)) {
      rmSync(join(dstDir, existing), { recursive: true, force: true });
    }
  }
  for (const [src, name, executable] of files) {
    if (!existsSync(src)) throw new Error(`Missing vendored HDC asset: ${src}`);
    copyIfChanged(src, join(dstDir, name), executable);
  }
  if (isLinux && process.platform === "linux" && spawnSync("which", ["patchelf"]).status === 0) {
    run("patchelf", ["--set-rpath", "$ORIGIN", join(dstDir, exeName)]);
  }
  console.log(`[build_native] Vendored HDC staged for ${target}: ${dstDir}`);
}

const { component, profile, target: rawTarget, staticOpenssl } = parseArgs(process.argv.slice(2));
const target = rawTarget || detectHostTriple();
const cfg = profile === "debug" ? "Debug" : "Release";

if (component === "hdc" || component === "all") stageHdc(target);
if (component === "core" || component === "all") buildCoreCli(target, cfg, staticOpenssl);
if (component === "hapsigner" || component === "all") buildHapsigner(target, cfg, staticOpenssl);
if (!["all", "core", "hapsigner", "hdc"].includes(component)) {
  throw new Error(`Unknown --component=${component} (expected all|core|hapsigner|hdc)`);
}
