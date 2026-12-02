import { NextResponse } from "next/server";
import { bridgeRelease } from "@/lib/generated/aim-bridge-package";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export async function GET() {
  return NextResponse.json(bridgeRelease, { headers: { "Cache-Control": "no-store" } });
}
