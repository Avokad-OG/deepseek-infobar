// Pure schedule, payload-validation and formatting helpers for the DeepSeek
// widget. Nothing here touches Qt or the network, so the whole file runs under
// node in tests/model.test.js.
//
// DeepSeek pricing footnote (checked 2026-12-22,
// https://api-docs.deepseek.com/quick_start/pricing):
//   Peak hours are 01:00-04:00 and 06:00-10:00 UTC, Monday through Friday,
//   excluding Chinese public holidays. All other hours are off-peak,
//   including weekends and Chinese public holidays in full.
// Off-peak rates are half of the peak rates.

var HOUR_MS = 3600000
var DAY_MS = 86400000
var MINUTE_MS = 60000

// Official Chinese public holiday breaks (not only the statutory days) from
// the State Council General Office notices:
//   2026: 国办发明电〔2025〕7号, https://www.gov.cn/zhengce/zhengceku/202511/content_7047091.htm
//   2027: 国办发明电〔2026〕10号, https://www.gov.cn/zhengce/content/202611/content_7085101.htm
// Make-up working weekends stay weekends and are therefore already off-peak
// under DeepSeek's "including weekends" rule. Add the next year's published
// ranges here when the State Council announces them.
var HOLIDAY_RANGES = [
  // 2026
  ["2026-01-01", "2026-01-03", "newYear"],
  ["2026-02-15", "2026-02-23", "springFestival"],
  ["2026-04-04", "2026-04-06", "qingming"],
  ["2026-05-01", "2026-05-05", "labourDay"],
  ["2026-06-19", "2026-06-21", "dragonBoat"],
  ["2026-09-25", "2026-09-27", "midAutumn"],
  ["2026-10-01", "2026-10-07", "nationalDay"],
  // 2027
  ["2027-01-01", "2027-01-03", "newYear"],
  ["2027-02-05", "2027-02-13", "springFestival"],
  ["2027-04-03", "2027-04-05", "qingming"],
  ["2027-05-01", "2027-05-05", "labourDay"],
  ["2027-06-09", "2027-06-09", "dragonBoat"],
  ["2027-09-15", "2027-09-15", "midAutumn"],
  ["2027-10-01", "2027-10-07", "nationalDay"]
]

var PEAK_WINDOWS = [
  { startHour: 1, endHour: 4 },
  { startHour: 6, endHour: 10 }
]

var HOLIDAY_NAMES = ["newYear", "springFestival", "qingming", "labourDay", "dragonBoat", "midAutumn", "nationalDay"]
var KEY_SOURCES = ["none", "saved", "env", "opencode", "pi", "omp", "dsh"]
var BALANCE_ERRORS = ["no_key", "auth", "network", "http", "rate_limit", "invalid_response", "too_large", "invalid_key", "save_failed", "internal"]
var KEY_ACTION_ERRORS = ["invalid_key", "save_failed", "internal"]
var CURRENCIES = ["USD", "CNY"]
var MAX_PAYLOAD_CHARS = 65536
var MAX_BALANCE_ENTRIES = 4

function pad2(value) {
  var n = Math.floor(Number(value))
  return (n < 10 ? "0" : "") + n
}

function validDateParts(year, month, day) {
  var t = Date.UTC(year, month, day)
  var d = new Date(t)
  return d.getUTCFullYear() === year && d.getUTCMonth() === month && d.getUTCDate() === day
}

function dayKey(year, month, day) {
  return year + "-" + pad2(month + 1) + "-" + pad2(day)
}

var holidayMap = null

function parseIsoDay(text) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(text || ""))
  if (!m) return null
  var year = parseInt(m[1], 10)
  var month = parseInt(m[2], 10) - 1
  var day = parseInt(m[3], 10)
  return validDateParts(year, month, day) ? { year: year, month: month, day: day, ms: Date.UTC(year, month, day) } : null
}

function buildHolidayMap(ranges) {
  var map = {}
  for (var i = 0; i < ranges.length; i++) {
    var range = ranges[i]
    if (!range || range.length < 3) continue
    var name = String(range[2])
    if (HOLIDAY_NAMES.indexOf(name) === -1) continue
    var start = parseIsoDay(range[0])
    var end = parseIsoDay(range[1])
    if (!start || !end || end.ms < start.ms) continue
    var span = Math.round((end.ms - start.ms) / DAY_MS)
    if (span > 31) continue
    for (var offset = 0; offset <= span; offset++) {
      var d = new Date(start.ms + offset * DAY_MS)
      map[dayKey(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate())] = name
    }
  }
  return map
}

function holidayMapFor(ranges) {
  if (ranges) return buildHolidayMap(ranges)
  if (!holidayMap) holidayMap = buildHolidayMap(HOLIDAY_RANGES)
  return holidayMap
}

// Returns the holiday id ("nationalDay", ...) for a UTC civil day, or "".
function holidayForDay(year, month, day, ranges) {
  return holidayMapFor(ranges)[dayKey(year, month, day)] || ""
}

function isWeekendWeekday(weekday) {
  return weekday === 0 || weekday === 6
}

function isPeakDay(year, month, day, ranges) {
  var weekday = new Date(Date.UTC(year, month, day)).getUTCDay()
  return !isWeekendWeekday(weekday) && holidayForDay(year, month, day, ranges) === ""
}

// The next peak-window start strictly after `ms`, searching up to 400 days so
// a mis-edited calendar cannot loop forever.
function nextPeakStart(ms, year, month, day, ranges) {
  for (var offset = 0; offset < 400; offset++) {
    var dayStart = Date.UTC(year, month, day + offset)
    var civil = new Date(dayStart)
    var y = civil.getUTCFullYear()
    var m = civil.getUTCMonth()
    var d = civil.getUTCDate()
    if (!isPeakDay(y, m, d, ranges)) continue
    for (var i = 0; i < PEAK_WINDOWS.length; i++) {
      var start = dayStart + PEAK_WINDOWS[i].startHour * HOUR_MS
      if (start > ms) return start
    }
  }
  return ms + DAY_MS
}

// Schedule state at instant `ms` (epoch milliseconds):
//   peak        true inside a weekday peak window
//   reason      "peak" | "holiday" | "weekend" | "outside_hours"
//   holiday     holiday id when the UTC day is a Chinese public holiday
//   peakDay     whether the UTC day has any peak windows at all
//   nextChange  epoch ms of the next peak<->off-peak boundary
//   nextPeak    whether the state at nextChange is peak (false => off-peak)
// `ranges` is only for tests; production uses the bundled official calendar.
function scheduleAt(ms, ranges) {
  var t = Number(ms)
  if (!isFinite(t)) t = 0
  var date = new Date(t)
  var year = date.getUTCFullYear()
  var month = date.getUTCMonth()
  var day = date.getUTCDate()
  var weekday = date.getUTCDay()
  var holiday = holidayForDay(year, month, day, ranges)
  var weekend = isWeekendWeekday(weekday)
  var peakDay = !weekend && holiday === ""
  var dayStart = Date.UTC(year, month, day)
  var offset = t - dayStart
  var activeWindow = null

  if (peakDay) {
    for (var i = 0; i < PEAK_WINDOWS.length; i++) {
      var win = PEAK_WINDOWS[i]
      var windowStartOffset = win.startHour * HOUR_MS
      var windowEndOffset = win.endHour * HOUR_MS
      if (offset >= windowStartOffset && offset < windowEndOffset) {
        activeWindow = { start: dayStart + windowStartOffset, end: dayStart + windowEndOffset }
        break
      }
    }
  }

  var peak = activeWindow !== null
  var reason = peak ? "peak" : (holiday !== "" ? "holiday" : (weekend ? "weekend" : "outside_hours"))
  var nextChange = peak ? activeWindow.end : nextPeakStart(t, year, month, day, ranges)

  return {
    peak: peak,
    reason: reason,
    holiday: holiday,
    weekday: weekday,
    peakDay: peakDay,
    windowStart: activeWindow ? activeWindow.start : 0,
    windowEnd: activeWindow ? activeWindow.end : 0,
    nextChange: nextChange,
    nextPeak: !peak
  }
}

// 24-hour band for the current UTC day: peak windows on workdays, a single
// off-peak segment on weekends and Chinese public holidays.
function daySegments(peakDay) {
  if (!peakDay) return [{ start: 0, end: 24, fraction: 1, peak: false }]
  return [
    { start: 0, end: 1, fraction: 1 / 24, peak: false },
    { start: 1, end: 4, fraction: 3 / 24, peak: true },
    { start: 4, end: 6, fraction: 2 / 24, peak: false },
    { start: 6, end: 10, fraction: 4 / 24, peak: true },
    { start: 10, end: 24, fraction: 14 / 24, peak: false }
  ]
}

function utcFractionOfDay(ms) {
  var t = Number(ms)
  if (!isFinite(t)) t = 0
  var mod = t % DAY_MS
  if (mod < 0) mod += DAY_MS
  return mod / DAY_MS
}

// Countdown pieces, rounded up to the next whole minute so a countdown never
// reads 0m while a transition is still in the future.
function durationParts(ms) {
  var value = Number(ms)
  if (!isFinite(value) || value < 0) value = 0
  var totalMinutes = Math.max(1, Math.ceil(value / MINUTE_MS))
  var days = Math.floor(totalMinutes / 1440)
  var hours = Math.floor((totalMinutes % 1440) / 60)
  var minutes = totalMinutes % 60
  return { days: days, hours: hours, minutes: minutes, totalMinutes: totalMinutes }
}

function formatUtcTime(ms, digitFormatter) {
  var d = new Date(Number(ms))
  if (isNaN(d.getTime())) d = new Date(0)
  var text = pad2(d.getUTCHours()) + ":" + pad2(d.getUTCMinutes())
  if (typeof digitFormatter !== "function") return text
  return text.split("").map(function(ch) {
    return ch >= "0" && ch <= "9" ? String(digitFormatter(parseInt(ch, 10), 0)) : ch
  }).join("")
}

function includes(list, value) {
  return list.indexOf(value) !== -1
}

function validKeySource(value) {
  return includes(KEY_SOURCES, value)
}

function parseAmount(value) {
  if (typeof value !== "string") return null
  var text = value.trim()
  if (text.length === 0 || text.length > 32) return null
  if (!/^\d{1,12}(\.\d{1,8})?$/.test(text)) return null
  var amount = Number(text)
  if (!isFinite(amount) || amount < 0 || amount > 1e12) return null
  return text
}

function invalidBalance(error, keySource, status) {
  return {
    ok: false,
    error: includes(BALANCE_ERRORS, error) ? error : "invalid_response",
    status: status || 0,
    keySource: validKeySource(keySource) ? keySource : "none",
    available: false,
    balances: []
  }
}

// Validate the helper's JSON before any of it reaches a label, tooltip, or
// popup. Amounts and currencies are constrained to fixed shapes, so markup or
// other unexpected text from a response can never be displayed.
function parseBalancePayload(raw) {
  if (typeof raw !== "string" || raw.length === 0 || raw.length > MAX_PAYLOAD_CHARS)
    return invalidBalance("invalid_response", "none", 0)

  var data
  try {
    data = JSON.parse(raw)
  } catch (e) {
    return invalidBalance("invalid_response", "none", 0)
  }
  if (!data || typeof data !== "object" || Array.isArray(data))
    return invalidBalance("invalid_response", "none", 0)

  var source = validKeySource(data.keySource) ? data.keySource : "none"

  if (data.ok !== true) {
    var status = 0
    if (typeof data.status === "number" && isFinite(data.status) && Math.floor(data.status) === data.status) {
      var n = Math.round(data.status)
      if (n >= 100 && n <= 599) status = n
    }
    return invalidBalance(typeof data.error === "string" ? data.error : "invalid_response", source, status)
  }

  if (typeof data.available !== "boolean" || !Array.isArray(data.balances) || data.balances.length < 1 || data.balances.length > MAX_BALANCE_ENTRIES)
    return invalidBalance("invalid_response", source, 0)

  var balances = []
  var seen = {}
  for (var i = 0; i < data.balances.length && balances.length < MAX_BALANCE_ENTRIES; i++) {
    var entry = data.balances[i]
    if (!entry || typeof entry !== "object" || Array.isArray(entry)) continue
    var currency = String(entry.currency || "").trim().toUpperCase()
    if (!includes(CURRENCIES, currency) || seen[currency]) continue
    var total = parseAmount(entry.total)
    var granted = parseAmount(entry.granted)
    var toppedUp = parseAmount(entry.toppedUp)
    if (total === null || granted === null || toppedUp === null) continue
    seen[currency] = true
    balances.push({ currency: currency, total: total, granted: granted, toppedUp: toppedUp })
  }
  if (balances.length === 0) return invalidBalance("invalid_response", source, 0)

  return {
    ok: true,
    error: "",
    status: 0,
    keySource: source,
    available: data.available,
    balances: balances
  }
}

// Result of save-key / forget-key helper actions; it carries no balance.
function parseKeyActionPayload(raw) {
  if (typeof raw !== "string" || raw.length === 0 || raw.length > 4096)
    return { ok: false, error: "save_failed", removed: false }
  var data
  try {
    data = JSON.parse(raw)
  } catch (e) {
    return { ok: false, error: "save_failed", removed: false }
  }
  if (!data || typeof data !== "object" || Array.isArray(data))
    return { ok: false, error: "save_failed", removed: false }
  if (data.ok === true) return { ok: true, error: "", removed: data.removed === true }
  return {
    ok: false,
    error: includes(KEY_ACTION_ERRORS, data.error) ? data.error : "save_failed",
    removed: false
  }
}

// Prefer the configured currency when DeepSeek reports it; otherwise show the
// first funded currency, and with none funded the first returned.
function selectPrimaryBalance(balances, preferredCurrency) {
  if (!balances || balances.length === 0) return null
  var preferred = String(preferredCurrency || "auto").trim().toUpperCase()
  if (includes(CURRENCIES, preferred)) {
    for (var i = 0; i < balances.length; i++)
      if (balances[i] && balances[i].currency === preferred) return balances[i]
  }
  for (var j = 0; j < balances.length; j++)
    if (balances[j] && Number(balances[j].total) > 0) return balances[j]
  return balances[0]
}

function currencySymbol(currency) {
  var code = String(currency || "").toUpperCase()
  if (code === "USD") return "$"
  if (code === "CNY") return "¥"
  return code === "" ? "" : code + " "
}

function formatMoney(value, currency, formatter) {
  var n = Number(value)
  if (!isFinite(n)) n = 0
  var decimals = n !== 0 && Math.abs(n) < 0.01 ? 4 : 2
  if (typeof formatter === "function") return currencySymbol(currency) + formatter(n, decimals)
  return currencySymbol(currency) + n.toFixed(decimals)
}

if (typeof module !== "undefined") {
  module.exports = {
    HOLIDAY_RANGES: HOLIDAY_RANGES,
    PEAK_WINDOWS: PEAK_WINDOWS,
    KEY_SOURCES: KEY_SOURCES,
    BALANCE_ERRORS: BALANCE_ERRORS,
    holidayForDay: holidayForDay,
    isPeakDay: isPeakDay,
    scheduleAt: scheduleAt,
    daySegments: daySegments,
    utcFractionOfDay: utcFractionOfDay,
    durationParts: durationParts,
    formatUtcTime: formatUtcTime,
    parseBalancePayload: parseBalancePayload,
    parseKeyActionPayload: parseKeyActionPayload,
    selectPrimaryBalance: selectPrimaryBalance,
    currencySymbol: currencySymbol,
    formatMoney: formatMoney
  }
}
