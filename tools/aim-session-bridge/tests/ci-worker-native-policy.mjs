// Real Windows PowerShell provider and isolated worker; harmless native helper
// stub instead of vendor DLL. Inherit the explicitly selected process policy.
import assert from "node:assert/strict";
import {mkdtemp,mkdir,copyFile,writeFile,stat,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join,dirname} from "node:path";
import {fileURLToPath,pathToFileURL} from "node:url";
assert.equal(process.platform,"win32");
assert.equal(process.env.PSExecutionPolicyPreference?.toLowerCase(),"bypass","CI must start through process-scoped policy launcher");
const root=dirname(fileURLToPath(import.meta.url));
const dir=await mkdtemp(join(tmpdir(),"mm-native-policy-"));
try {
 for(const d of ["lib","native","watch"])await mkdir(join(dir,d));
 for(const f of ["aim-parse-worker.mjs","aim-official-dll-provider.mjs"])await copyFile(join(root,"../lib",f),join(dir,"lib",f));
 await writeFile(join(dir,"lib/aim-parser.mjs"),[
  'import {readAimOfficialDllSession} from "./aim-official-dll-provider.mjs";',
  'export function parseAimSession(buffer,options){',
  'if(process.env.MM_BRIDGE_KEY||process.env.CI_CUSTOM_BRIDGE_SECRET)throw Error("credential inherited");',
  'if(process.env.PSExecutionPolicyPreference?.toLowerCase()!=="bypass")throw Error("process policy lost");',
  'return readAimOfficialDllSession(options.filePath,{dllPath:options.aimDllPath});',
  '}'
 ].join("\n"));
 await writeFile(join(dir,"native/read-aim-official.ps1"),[
  'param([string]$FilePath,[string]$DllPath)',
  '$ErrorActionPreference = "Stop"',
  'if ((Get-ExecutionPolicy -Scope Process) -ne "Bypass") { throw "Process policy not inherited" }',
  'if ($env:MM_BRIDGE_KEY -or $env:CI_CUSTOM_BRIDGE_SECRET) { throw "Credential inherited" }',
  'if (-not (Test-Path -LiteralPath $FilePath) -or -not (Test-Path -LiteralPath $DllPath)) { throw "Missing staged inputs" }',
  '@{ok=$true;policy=(Get-ExecutionPolicy -Scope Process).ToString()} | ConvertTo-Json -Compress'
 ].join("\r\n"));
 const input=join(dir,"watch","sample.xrk"),dll=join(dir,"native","MatLabXRK.dll");
 await writeFile(input,"synthetic");await writeFile(dll,"not a real dll");
 process.env.MM_BRIDGE_KEY="synthetic-key-not-for-network";process.env.CI_CUSTOM_BRIDGE_SECRET="synthetic";
 const {parseAimIsolated}=await import(pathToFileURL(join(dir,"lib","aim-parse-worker.mjs")).href);
 const result=await parseAimIsolated(input,{fileStat:await stat(input),watchFolders:[join(dir,"watch")],timingProvider:"aim_official_dll",aimDllPath:dll});
 assert.equal(result.parsed.ok,true);assert.equal(result.parsed.policy,"Bypass");
 console.log("PASS real PowerShell child inherits launcher process policy without inheriting Bridge credentials");
}finally{await rm(dir,{recursive:true,force:true,maxRetries:4,retryDelay:200});}
