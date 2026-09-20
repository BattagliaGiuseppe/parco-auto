function text(value) {
  if (value === null || value === undefined) return "";
  return String(value).trim();
}

function normalizeYear(raw) {
  const n = Number(raw);
  if (!Number.isInteger(n)) return null;
  if (String(raw).length === 2) return n >= 70 ? 1900 + n : 2000 + n;
  return n;
}

function parseTime(raw) {
  const value = text(raw);
  if (!value) return { hour: 0, minute: 0, second: 0, millisecond: 0, raw: null, valid: true };
  const m = value.match(/^(\d{1,2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,3}))?)?\s*$/);
  if (!m) return { valid: false, raw: value };
  const hour = Number(m[1]);
  const minute = Number(m[2]);
  const second = Number(m[3] || 0);
  const millisecond = Number(String(m[4] || "0").padEnd(3, "0"));
  const valid = hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59 && second >= 0 && second <= 59 && millisecond >= 0 && millisecond <= 999;
  return { hour, minute, second, millisecond, raw: value, valid };
}

function localDate(year, month, day, time) {
  if (!Number.isInteger(year) || !Number.isInteger(month) || !Number.isInteger(day)) return null;
  if (year < 1990 || year > 2200 || month < 1 || month > 12 || day < 1 || day > 31) return null;
  const d = new Date(year, month - 1, day, time.hour, time.minute, time.second, time.millisecond);
  if (
    d.getFullYear() !== year ||
    d.getMonth() !== month - 1 ||
    d.getDate() !== day ||
    d.getHours() !== time.hour ||
    d.getMinutes() !== time.minute ||
    d.getSeconds() !== time.second
  ) return null;
  return d;
}

function result(date, status, format, rawDate, rawTime, reason = null) {
  return {
    date,
    validation: {
      status,
      format,
      raw_date: rawDate || null,
      raw_time: rawTime || null,
      reason,
      official_ingest_ready: status === "validated",
    },
  };
}

/**
 * Strict parser for AiM/Race Studio metadata dates.
 * Numeric D/M/Y vs M/D/Y is accepted only when it is unambiguous.
 * Ambiguous values such as 05/06/2026 are intentionally fail-closed.
 * Date objects are created in the local Windows timezone, matching Race Studio local timestamps.
 */
export function parseAimMetadataDate(dateValue, timeValue) {
  const rawDate = text(dateValue);
  const rawTime = text(timeValue);
  if (!rawDate) return result(null, "missing", null, null, rawTime, "date_metadata_missing");

  const time = parseTime(rawTime);
  if (!time.valid) return result(null, "invalid", null, rawDate, rawTime, "invalid_time");

  // ISO / year-first date. We parse components ourselves to avoid browser/runtime locale rules.
  let m = rawDate.match(/^(\d{4})[\/.\-](\d{1,2})[\/.\-](\d{1,2})(?:[T\s].*)?$/);
  if (m) {
    const d = localDate(Number(m[1]), Number(m[2]), Number(m[3]), time);
    return d
      ? result(d, "validated", "ymd", rawDate, rawTime)
      : result(null, "invalid", "ymd", rawDate, rawTime, "invalid_calendar_date");
  }

  // Numeric date: decide DMY/MDY only when one of the first two fields is > 12.
  m = rawDate.match(/^(\d{1,2})[\/.\-](\d{1,2})[\/.\-](\d{2,4})$/);
  if (m) {
    const a = Number(m[1]);
    const b = Number(m[2]);
    const year = normalizeYear(m[3]);
    if (!year) return result(null, "invalid", "numeric", rawDate, rawTime, "invalid_year");

    let day;
    let month;
    let format;
    if (a > 12 && b >= 1 && b <= 12) {
      day = a; month = b; format = "dmy";
    } else if (b > 12 && a >= 1 && a <= 12) {
      month = a; day = b; format = "mdy";
    } else if (a >= 1 && a <= 12 && b >= 1 && b <= 12) {
      return result(null, "ambiguous", "numeric_ambiguous", rawDate, rawTime, "day_month_order_ambiguous");
    } else {
      return result(null, "invalid", "numeric", rawDate, rawTime, "invalid_day_or_month");
    }

    const d = localDate(year, month, day, time);
    return d
      ? result(d, "validated", format, rawDate, rawTime)
      : result(null, "invalid", format, rawDate, rawTime, "invalid_calendar_date");
  }

  // Textual month names are unambiguous enough for the native parser; numeric-only strings never reach here.
  if (/[A-Za-zÀ-ÿ]/.test(rawDate)) {
    const candidate = new Date(`${rawDate}${rawTime ? ` ${rawTime}` : ""}`);
    if (!Number.isNaN(candidate.getTime())) return result(candidate, "validated", "text_month", rawDate, rawTime);
    return result(null, "invalid", "text_month", rawDate, rawTime, "unrecognized_textual_date");
  }

  return result(null, "invalid", null, rawDate, rawTime, "unrecognized_date_format");
}
