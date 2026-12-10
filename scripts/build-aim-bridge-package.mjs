// Build-time distribution of only the reviewed, public Bridge client files.
import { readFileSync, writeFileSync, mkdirSync, realpathSync, statSync } from "node:fs";
import { resolve, dirname, sep } from "node:path";
import { deflateRawSync, inflateRawSync } from "node:zlib";
import { createHash } from "node:crypto";

export const PACKAGE_FILES = Object.freeze([
  "INSTALL_WINDOWS.bat", "UPDATE_WINDOWS.bat", "STATUS_WINDOWS.bat", "TEST_PAIR_OFFLINE.bat", "TEST_WATCHER_OFFLINE.bat", "TEST_UPGRADE_OFFLINE.bat",
  "GUIDA_WINDOWS.txt", "package.json", "config.example.json", "src.mjs",
  "lib/aim-date.mjs", "lib/aim-official-dll-provider.mjs", "lib/aim-parser.mjs", "lib/aim-parse-worker.mjs",
  "lib/lap-normalization.mjs", "lib/production-import-policy.mjs", "lib/import-outcome.mjs",
  "native/install-aim-official-dll.ps1", "native/prepare-x64-staging.ps1", "native/read-aim-official.ps1",
  "windows/Install-AiM-Bridge.ps1", "windows/Run-AiM-Bridge.ps1", "windows/Start-AiM-Bridge.ps1",
  "windows/Status-AiM-Bridge.ps1", "windows/Stop-AiM-Bridge.ps1", "windows/Uninstall-AiM-Bridge.ps1",
  "windows/Upgrade-BridgeHealth.ps1", "windows/Test-AiM-PairOffline.ps1", "tests/offline-pair.mjs", "windows/Test-AiM-WatcherOffline.ps1", "windows/Test-AiM-UpgradeOffline.ps1", "tests/offline-watch-pair.mjs",
]);
const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");
function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

// ZIP32, UTF-8 filenames, deflate, deterministic 1980-01-01 timestamps.
export function createZip(entries) {
  if (!entries.length || entries.length > 65535) throw new Error("Invalid ZIP entry count");
  const parts = [], directory = [], seen = new Set();
  let offset = 0;
  for (const { name, bytes } of entries) {
    if (!/^[A-Za-z0-9._/-]+$/.test(name) || name.startsWith("/") || name.split("/").some(part => !part || part === "." || part === "..") || seen.has(name)) throw new Error("Unsafe ZIP path: " + name);
    seen.add(name);
    const filename = Buffer.from(name, "utf8");
    const compressed = deflateRawSync(bytes, { level: 9 });
    const crc = crc32(bytes);
    if (!inflateRawSync(compressed).equals(bytes)) throw new Error("ZIP roundtrip failed: " + name);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt16LE(33, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(bytes.length, 22);
    local.writeUInt16LE(filename.length, 26);
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8);
    central.writeUInt16LE(8, 10);
    central.writeUInt16LE(33, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(compressed.length, 20);
    central.writeUInt32LE(bytes.length, 24);
    central.writeUInt16LE(filename.length, 28);
    central.writeUInt32LE(offset, 42);
    parts.push(local, filename, compressed);
    directory.push(central, filename);
    offset += local.length + filename.length + compressed.length;
  }
  const central = Buffer.concat(directory);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(central.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...parts, central, end]);
}

export function buildAimBridgePackage(projectRoot = process.cwd(), artifactDirectory = null) {
  const root = realpathSync(resolve(projectRoot, "tools/aim-session-bridge"));
  const entries = PACKAGE_FILES.map(name => {
    const path = realpathSync(resolve(root, name));
    if (!path.startsWith(root + sep) || !statSync(path).isFile()) throw new Error("Invalid Bridge source: " + name);
    return { name, bytes: readFileSync(path) };
  });
  const source = entries.find(e => e.name === "src.mjs").bytes.toString("utf8");
  const version = source.match(/^const BRIDGE_VERSION = "(p\d+(?:\.\d+)+)";$/m)?.[1];
  if (version !== "p2.9.5.3.4") throw new Error("Review release metadata and updater before publishing another version");
  const upgradeFrom = ["p2.9.5.2.4", "p2.9.5.3.1", "p2.9.5.3.2", "p2.9.5.3.3"];
  const files = Object.fromEntries(entries.map(e => [e.name, sha256(e.bytes)]));
  const inside = { version, upgrade_from: upgradeFrom, files };
  const manifestBytes = Buffer.from(JSON.stringify(inside, null, 2) + "\n", "utf8");
  const zip = createZip([...entries, { name: "release-manifest.json", bytes: manifestBytes }]);
  const release = {
    version,
    filename: "MM_AiM_Bridge_" + version.toUpperCase() + ".zip",
    sha256: sha256(zip),
    size_bytes: zip.length,
    download_path: "/api/connected/bridge-release/download",
    upgrade_from: upgradeFrom,
    platform: "windows-x64",
  };
  const out = resolve(projectRoot, "lib/generated/aim-bridge-package.ts");
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, "// Generated by build-aim-bridge-package.mjs; server-side only.\nexport const bridgeRelease = " + JSON.stringify(release) + ";\nexport const archiveBase64 = " + JSON.stringify(zip.toString("base64")) + ";\n", "utf8");
  if (artifactDirectory) {
    const artifactRoot = resolve(artifactDirectory);
    mkdirSync(artifactRoot, {recursive:true});
    writeFileSync(resolve(artifactRoot,release.filename),zip);
    writeFileSync(resolve(artifactRoot,release.filename+".sha256"),release.sha256+"  "+release.filename+"\n");
    writeFileSync(resolve(artifactRoot,"release.json"),JSON.stringify(release,null,2)+"\n");
  }
  console.log("AiM Bridge package " + version + ": " + zip.length + " bytes; SHA256 " + release.sha256);
  return release;
}
