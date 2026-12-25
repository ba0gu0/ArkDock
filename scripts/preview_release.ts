import { createHash } from "node:crypto";
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import assert from "node:assert/strict";
import config from "../desktop/src-tauri/tauri.conf.json";
import { version } from "../desktop/package.json";

const directory = process.argv[2];
assert(directory, "Pass the directory containing the signed desktop bundle and mobile HAP");
assert.match(version, /^\d+\.\d+\.\d+(-rc\.\d+)?$/);
assert.equal(config.version, version);
const mobile = JSON.parse(readFileSync("mobile/AppScope/app.json5", "utf8"));
const tag = "v" + version;
const base = "https://github.com/ba0gu0/ArkDock/releases/download/" + tag + "/";
const hap = "arkdock-mobile-unsigned.hap";
const files = readdirSync(directory);
function single(suffix: string) {
  const names = files.filter(name => name.endsWith(suffix));
  assert.equal(names.length, 1, "Expected one " + suffix);
  return names[0];
}
const targets = {
  "darwin-aarch64": single("-arm64.app.tar.gz"),
  "darwin-x86_64": single("-x86_64.app.tar.gz"),
  "windows-x86_64": single("setup.exe"),
  "linux-x86_64": single(".AppImage"),
};
const installers = [single("_aarch64.dmg"), single("_x64.dmg"), single(".deb")];
const data = (name: string) => readFileSync(resolve(directory, name));
const hash = (name: string) => createHash("sha256").update(data(name)).digest("hex");
const manifest = {
  version,
  notes: "方舟坞 " + tag + " · 设备同步、应用商店与本地自签",
  platforms: Object.fromEntries(Object.entries(targets).map(([target, file]) => [
    target, { url: base + encodeURIComponent(file), signature: data(file + ".sig").toString().trim() },
  ])),
  mobile: {
    latest_version: mobile.app.versionName,
    version_code: mobile.app.versionCode,
    download_url: base + hap,
    sha256: hash(hap),
  },
};
const body = JSON.stringify(manifest, null, 2) + "\n";
const preview = "updates/preview.json";
const assets = [
  hap, hap + ".sha256", ...installers, "latest.json",
  ...Object.values(targets).flatMap(name => [name, name + ".sig"]),
];
const sums = () => assets.map(name => hash(name) + "  " + name + "\n").join("");
assert.equal(data(hap + ".sha256").toString().trim(), hash(hap) + "  " + hap);
if (process.argv[3] === "--generate") {
  mkdirSync("updates", { recursive: true });
  writeFileSync(preview, body);
  writeFileSync(resolve(directory, "latest.json"), body);
  writeFileSync(resolve(directory, "SHA256SUMS"), sums());
} else {
  assert.equal(process.argv[3], tag, "Unexpected release tag");
  if (process.argv[4] !== "--remote") assert.equal(readFileSync(preview, "utf8"), body);
  assert.equal(data("latest.json").toString(), body);
  assert.equal(data("SHA256SUMS").toString(), sums());
}
console.log("Verified", tag, "with", assets.length, "assets");
