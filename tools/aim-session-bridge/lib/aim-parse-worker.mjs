// Run synchronous AiM parsing and the native DLL outside the monitor process.
import { fork, execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, readFileSync, readdirSync } from "node:fs";
import { mkdtemp, realpath, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { parseAimSession } from "./aim-parser.mjs";

const workerPath = fileURLToPath(import.meta.url);
const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");
const isInside = (parent, child) => {
  const rel = relative(parent, child);
  return rel === "" || (!isAbsolute(rel) && rel !== ".." && !rel.startsWith(".." + sep));
};

// Parsing is local: do not inherit API credentials, arbitrary NODE_OPTIONS
// or custom credential variables in the worker/native parser environment.
const workerEnvKeys = new Set(["PATH","PATHEXT","SYSTEMROOT","WINDIR","COMSPEC","TEMP","TMP","TMPDIR","SYSTEMDRIVE","PROGRAMFILES","PROGRAMFILES(X86)","PROGRAMW6432","COMMONPROGRAMFILES","COMMONPROGRAMFILES(X86)","USERPROFILE","LOCALAPPDATA","APPDATA","HOMEDRIVE","HOMEPATH","HOME","LANG","LC_ALL","LC_CTYPE","TZ","PSMODULEPATH","PSEXECUTIONPOLICYPREFERENCE"]);
// Preserve the launcher-selected process-scoped PowerShell policy, including
// restrictive policies. Never set or relax machine/user policy here.
function parserEnvironment() {
  return Object.fromEntries(Object.entries(process.env).filter(([key]) => workerEnvKeys.has(key.toUpperCase())));
}
function runWorker(request, timeoutMs = 180000) {
  return new Promise((resolvePromise, reject) => {
    const child = fork(workerPath, ["--aim-parse-worker"], {
      execArgv: [], env: parserEnvironment(), cwd: request.scratch, windowsHide: true, stdio: ["ignore", "ignore", "ignore", "ipc"]
    });
    let reply, failure, timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      if (process.platform === "win32" && child.pid) {
        execFile("taskkill.exe", ["/PID", String(child.pid), "/T", "/F"],
          { windowsHide: true, timeout: 10000 }, () => {
            if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
          });
      } else {
        child.kill("SIGKILL");
      }
    }, timeoutMs);
    child.once("error", err => { failure = err; });
    child.on("message", message => { reply = message; });
    child.once("close", code => {
      clearTimeout(timer);
      if (timedOut) return reject(new Error("Timeout elaborazione AiM (" + Math.round(timeoutMs/1000) + "s)."));
      if (failure) return reject(failure);
      if (code !== 0 || !reply?.ok) return reject(new Error(reply?.error || "Worker AiM terminato senza risultato."));
      resolvePromise(reply.result);
    });
    child.send(request, error => {
      if (error) {
        failure = error;
        child.kill("SIGKILL");
      }
    });
  });
}

export async function parseAimIsolated(filePath, options) {
  const root = await realpath(tmpdir());
  const scratch = await mkdtemp(join(root, "mm-aim-"));
  try {
    for (const folder of options.watchFolders || []) {
      const absolute = resolve(folder);
      const actual = await realpath(absolute).catch(() => absolute);
      if (isInside(actual, scratch)) {
        throw new Error("Cartella temporanea AiM inclusa nelle cartelle monitorate.");
      }
    }
    return await runWorker({
      filePath: resolve(filePath), scratch,
      fileStat: { mtimeMs: options.fileStat.mtimeMs, size: options.fileStat.size },
      timingProvider: options.timingProvider,
      aimDllPath: (options.aimDllPath || process.env.MM_AIM_DLL_PATH) ? resolve(options.aimDllPath || process.env.MM_AIM_DLL_PATH) : ""
    }, Number.isFinite(options.timeoutMs) ? Math.min(180000, Math.max(100, options.timeoutMs)) : 180000);
  } finally {
    await rm(scratch, { recursive: true, force: true, maxRetries: 3, retryDelay: 200 });
  }
}

if (process.argv[2] === "--aim-parse-worker" && process.send) {
  process.once("message", request => {
    try {
      const fileName = basename(request.filePath);
      const stagedPath = join(request.scratch, fileName);
      copyFileSync(request.filePath, stagedPath);
      const buffer = readFileSync(stagedPath);
      if (buffer.length !== request.fileStat.size) throw new Error("File AiM modificato durante la copia.");
      const hash = sha256(buffer);
      const parsed = parseAimSession(buffer, {
        fileName, fileStat: request.fileStat, filePath: stagedPath,
        timingProvider: request.timingProvider, aimDllPath: request.aimDllPath
      });
      const extension = extname(fileName).toLowerCase();
      let canonicalXrkSha256 = extension === ".xrk" ? hash : null;
      if (extension === ".xrz") {
        const expected = fileName.slice(0, -4).toLowerCase() + ".xrk";
        const matches = readdirSync(request.scratch, { withFileTypes: true })
          .filter(entry => entry.isFile() && entry.name.toLowerCase() === expected);
        if (matches.length === 1) canonicalXrkSha256 = sha256(readFileSync(join(request.scratch, matches[0].name)));
      }
      process.send({ ok: true, result: { parsed, hash, canonicalXrkSha256 } }, () => process.disconnect());
    } catch (error) {
      process.send({ ok: false, error: error instanceof Error ? error.message : String(error) }, () => process.disconnect());
    }
  });
}
