// Standalone test: synthetic parser, no AiM DLL, no database access.
import assert from "node:assert/strict";
import { copyFile, mkdtemp, writeFile, stat, readdir, access, rm, mkdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const sandbox = await mkdtemp(join(tmpdir(), "mm-worker-test-"));
const watch = join(sandbox, "watch");
try {
  await mkdir(watch);
  await copyFile(join(here, "../lib/aim-parse-worker.mjs"), join(sandbox, "aim-parse-worker.mjs"));
  await writeFile(join(sandbox, "aim-parser.mjs"), [
    'import { writeFileSync, realpathSync } from "node:fs";',
    'import { dirname } from "node:path";',
    'const requireExpectedCwd=p=>realpathSync(dirname(p));',
    'export function parseAimSession(buffer, options) {',
    '  if(process.env.MM_BRIDGE_KEY||process.env.CI_CUSTOM_BRIDGE_SECRET||process.env.NODE_OPTIONS) throw new Error("credential or preload inherited");',
    '  if(options.fileName==="timeout.xrz") { const end=Date.now()+30000; while(Date.now()<end){} }',
    '  const end=Date.now()+250; while(Date.now()<end){}',
    '  if(realpathSync(process.cwd())!==requireExpectedCwd(options.filePath)) throw new Error("worker cwd not isolated");',
    '  if(options.fileName==="bad.xrz") throw new Error("test parser error");',
    '  if(options.fileName.endsWith(".xrz") && options.fileName!=="missing.xrz")',
    '    writeFileSync(options.filePath.slice(0,-4)+".xrk","canonical content");',
    '  return {payload:{metadata:{source_file_name:options.fileName}}, staged:options.filePath};',
    '}'
  ].join("\n"));
  process.env.MM_BRIDGE_KEY = "synthetic-only-no-real-key";
  process.env.CI_CUSTOM_BRIDGE_SECRET = "synthetic-custom-secret";
  process.env.NODE_OPTIONS = "--require=nonexistent-worker-preload";
  const { parseAimIsolated } = await import(pathToFileURL(join(sandbox, "aim-parse-worker.mjs")).href);
  const call = async name => {
    const path = join(watch, name);
    await writeFile(path, name.endsWith(".xrk") ? "canonical content" : "compressed test");
    return parseAimIsolated(path, { fileStat: await stat(path), watchFolders: [watch], timingProvider: "auto" });
  };
  let ticks = 0, a;
  const timer = setInterval(() => ticks++, 10);
  try { a = await call("session.xrz"); } finally { clearInterval(timer); }
  assert(ticks > 5);
  console.log("PASS parent event loop stays responsive during synchronous parser");
  assert.deepEqual(await readdir(watch), ["session.xrz"]);
  await assert.rejects(access(a.parsed.staged));
  console.log("PASS staged output isolated and removed");
  const b = await call("session.xrk");
  assert.equal(a.canonicalXrkSha256, b.canonicalXrkSha256);
  assert.notEqual(a.hash, b.hash);
  console.log("PASS matching canonical hash for simulated equivalent pair");
  const c = await call("missing.xrz");
  assert.equal(c.canonicalXrkSha256, null);
  console.log("PASS missing canonical returned explicitly");
  await assert.rejects(call("bad.xrz"), /test parser error/);
  await call("session.xrk");
  console.log("PASS error propagation and subsequent parse");
  console.log("PASS parser receives neither Bridge credentials nor NODE_OPTIONS");
  const timeoutPath=join(watch,"timeout.xrz");
  await writeFile(timeoutPath,"synthetic timeout");
  const started=Date.now();
  await assert.rejects(parseAimIsolated(timeoutPath,{fileStat:await stat(timeoutPath),watchFolders:[watch],timingProvider:"auto",timeoutMs:1000}),/Timeout elaborazione AiM/);
  assert(Date.now()-started<18000,"worker timeout did not terminate promptly");
  await call("session.xrk");
  console.log("PASS isolated worker timeout and subsequent parse recovery");
  const path = join(watch, "session.xrz");
  await assert.rejects(parseAimIsolated(path, { fileStat: await stat(path), watchFolders: [tmpdir()] }), /Cartella temporanea/);
  console.log("PASS scratch inside watched root rejected");
} finally {
  await rm(sandbox, { recursive: true, force: true });
}
