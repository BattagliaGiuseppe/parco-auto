// Shared Bridge outcome contract. HTTP success alone never means imported.
const reviewCodes = new Set(["historical_hours_review","duplicate_conflict","routing_review","manual_turn_review"]);
const permanentCodes = new Set(["canonical_invalid","payload_invalid"]);
export function classifyImportOutcome(httpStatus, data) {
  const code = typeof data?.reason_code === "string" ? data.reason_code : "";
  if (httpStatus >= 200 && httpStatus < 300) {
    if (typeof data?.duplicate === "boolean" && typeof data?.session_id === "string" && data.session_id.trim() &&
        typeof data?.batch_id === "string" && data.batch_id.trim()) {
      return { kind: "uploaded", reason: data.duplicate ? "duplicate" : "imported" };
    }
    return { kind: "retry", reason: "invalid_success_response" };
  }
  if (httpStatus === 401 || httpStatus === 403) return { kind: "retry", reason: "bridge_authorization_required" };
  if (httpStatus === 429 || httpStatus >= 500 || httpStatus === 408) return { kind: "retry", reason: "server_temporarily_unavailable" };
  if (httpStatus === 409 && reviewCodes.has(code)) return { kind: "review", reason: code };
  if (httpStatus === 409) return { kind: "review", reason: "routing_review" };
  if (httpStatus === 400 && permanentCodes.has(code)) return { kind: "blocked", reason: code };
  // Unknown 4xx may reflect a changed server contract. Do not silently drop the file.
  return { kind: "retry", reason: "unclassified_ingest_error" };
}
