import assert from "node:assert/strict";
import { parseAimMetadataDate } from "../lib/aim-date.mjs";

const dmy = parseAimMetadataDate("19/04/2026", "09:42:29");
assert.equal(dmy.validation.status, "validated");
assert.equal(dmy.validation.format, "dmy");
assert.equal(dmy.date.getFullYear(), 2026);
assert.equal(dmy.date.getMonth(), 3);
assert.equal(dmy.date.getDate(), 19);

const mdy = parseAimMetadataDate("11/15/2025", "16:08:18");
assert.equal(mdy.validation.status, "validated");
assert.equal(mdy.validation.format, "mdy");
assert.equal(mdy.date.getFullYear(), 2025);
assert.equal(mdy.date.getMonth(), 10);
assert.equal(mdy.date.getDate(), 15);

const ambiguous = parseAimMetadataDate("05/06/2026", "10:00:00");
assert.equal(ambiguous.validation.status, "ambiguous");
assert.equal(ambiguous.validation.official_ingest_ready, false);
assert.equal(ambiguous.date, null);

const invalid = parseAimMetadataDate("31/02/2026", "10:00:00");
assert.equal(invalid.validation.status, "invalid");
assert.equal(invalid.validation.official_ingest_ready, false);

console.log("AiM date safety: OK");
