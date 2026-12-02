import { bridgeRelease, archiveBase64 } from "@/lib/generated/aim-bridge-package";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export async function GET() {
  const bytes = new Uint8Array(Buffer.from(archiveBase64, "base64"));
  if (bytes.length !== bridgeRelease.size_bytes) return new Response("Pacchetto non disponibile", { status: 503 });
  return new Response(bytes, { headers: {
    "Content-Type": "application/zip",
    "Content-Disposition": 'attachment; filename="' + bridgeRelease.filename + '"',
    "Content-Length": String(bytes.length),
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
  } });
}
