const assert = require("node:assert/strict")
const Model = require("../Model.js")

const iso = value => Date.parse(value)

function state(value, ranges) {
  return Model.scheduleAt(iso(value), ranges)
}

// ---- DeepSeek's published peak/off-peak windows (UTC) ----------------------

assert.equal(state("2026-12-22T00:59:59Z").peak, false)
assert.equal(state("2026-12-22T01:00:00Z").peak, true)
assert.equal(state("2026-12-22T03:59:59Z").peak, true)
assert.equal(state("2026-12-22T04:00:00Z").peak, false)
assert.equal(state("2026-12-22T05:59:59Z").peak, false)
assert.equal(state("2026-12-22T06:00:00Z").peak, true)
assert.equal(state("2026-12-22T09:59:59Z").peak, true)
assert.equal(state("2026-12-22T10:00:00Z").peak, false)

// Peak ends move to the end of the current window; off-peak moves to the next
// peak start, including across a gap, a night, a weekend and a holiday.
assert.deepEqual(
  (({ peak, reason, nextChange, nextPeak }) => ({ peak, reason, nextChange: new Date(nextChange).toISOString(), nextPeak }))(state("2026-12-22T02:00:00Z")),
  { peak: true, reason: "peak", nextChange: "2026-12-22T04:00:00.000Z", nextPeak: false }
)
assert.deepEqual(
  (({ peak, nextChange, nextPeak }) => ({ peak, nextChange: new Date(nextChange).toISOString(), nextPeak }))(state("2026-12-22T04:00:00Z")),
  { peak: false, nextChange: "2026-12-22T06:00:00.000Z", nextPeak: true }
)
assert.deepEqual(
  (({ peak, nextChange, nextPeak }) => ({ peak, nextChange: new Date(nextChange).toISOString(), nextPeak }))(state("2026-12-22T10:00:00Z")),
  { peak: false, nextChange: "2026-12-23T01:00:00.000Z", nextPeak: true }
)

// Weekends are off-peak all day, including make-up working weekends.
assert.equal(state("2026-12-26T02:00:00Z").reason, "weekend")
assert.equal(state("2026-12-26T02:00:00Z").peak, false)
assert.equal(state("2026-12-27T08:00:00Z").peak, false)
assert.equal(state("2027-01-31T02:00:00Z").peak, false) // Sunday make-up workday
assert.equal(new Date(state("2026-12-25T10:00:00Z").nextChange).toISOString(), "2026-12-28T01:00:00.000Z")

// Friday 10:00 is off-peak even though it is a weekday.
assert.equal(state("2026-12-25T10:00:00Z").peak, false)

// Christmas is not a Chinese public holiday.
assert.equal(state("2026-12-25T02:00:00Z").peak, true)

// ---- Official Chinese public holiday breaks ---------------------------------

assert.equal(state("2026-01-01T02:00:00Z").reason, "holiday")
assert.equal(state("2026-01-01T02:00:00Z").holiday, "newYear")
assert.equal(state("2026-02-16T02:00:00Z").holiday, "springFestival")
assert.equal(state("2026-04-06T08:00:00Z").holiday, "qingming")
assert.equal(state("2026-05-05T08:00:00Z").holiday, "labourDay")
assert.equal(state("2026-06-19T08:00:00Z").holiday, "dragonBoat")
assert.equal(state("2026-09-25T08:00:00Z").holiday, "midAutumn")
assert.equal(state("2026-10-01T02:00:00Z").holiday, "nationalDay")
assert.equal(state("2026-10-07T08:00:00Z").peak, false)
assert.equal(state("2026-10-08T02:00:00Z").peak, true)
assert.equal(new Date(state("2026-09-30T10:00:00Z").nextChange).toISOString(), "2026-10-08T01:00:00.000Z")

assert.equal(state("2027-01-01T02:00:00Z").holiday, "newYear")
assert.equal(state("2027-02-05T02:00:00Z").holiday, "springFestival")
assert.equal(state("2027-02-12T08:00:00Z").peak, false)
assert.equal(state("2027-02-15T02:00:00Z").peak, true)
assert.equal(new Date(state("2027-02-04T10:00:00Z").nextChange).toISOString(), "2027-02-15T01:00:00.000Z")
assert.equal(state("2027-04-03T02:00:00Z").holiday, "qingming")
assert.equal(state("2027-05-05T02:00:00Z").holiday, "labourDay")
assert.equal(state("2027-06-09T02:00:00Z").holiday, "dragonBoat")
assert.equal(state("2027-09-15T02:00:00Z").holiday, "midAutumn")
assert.equal(state("2027-10-07T02:00:00Z").holiday, "nationalDay")
assert.equal(state("2027-10-08T02:00:00Z").peak, true)

// A custom calendar with no holidays leaves a weekday peak day alone.
assert.equal(state("2026-10-01T02:00:00Z", []).peak, true)

// ---- Visual helpers ---------------------------------------------------------

const offPeakSegments = Model.daySegments(false)
assert.equal(offPeakSegments.length, 1)
assert.equal(offPeakSegments[0].peak, false)
assert.equal(offPeakSegments[0].fraction, 1)

const peakSegments = Model.daySegments(true)
assert.equal(peakSegments.reduce((sum, segment) => sum + segment.fraction, 0), 1)
assert.deepEqual(peakSegments.filter(segment => segment.peak).map(segment => [segment.start, segment.end]), [[1, 4], [6, 10]])
assert.equal(Model.utcFractionOfDay(iso("2026-12-22T12:00:00Z")), 0.5)

assert.deepEqual(Model.durationParts(0), { days: 0, hours: 0, minutes: 1, totalMinutes: 1 })
assert.deepEqual(Model.durationParts(90 * 60000), { days: 0, hours: 1, minutes: 30, totalMinutes: 90 })
assert.deepEqual(Model.durationParts((26 * 60 + 5) * 60000), { days: 1, hours: 2, minutes: 5, totalMinutes: 1565 })
assert.equal(Model.formatUtcTime(iso("2026-12-22T07:05:00Z")), "07:05")
assert.equal(Model.formatUtcTime(iso("2026-12-22T07:05:00Z"), (value, decimals) => value.toFixed(decimals)), "07:05")

// ---- Balance payload validation ---------------------------------------------

const validPayload = JSON.stringify({
  ok: true,
  available: true,
  keySource: "pi",
  balances: [
    { currency: "usd", total: "19.60", granted: "0.00", toppedUp: "19.60", extra: "<b>ignored</b>" },
    { currency: "CNY", total: "128.50", granted: "10.00", toppedUp: "118.50" }
  ]
})
assert.deepEqual(Model.parseBalancePayload(validPayload), {
  ok: true,
  error: "",
  status: 0,
  keySource: "pi",
  available: true,
  balances: [
    { currency: "USD", total: "19.60", granted: "0.00", toppedUp: "19.60" },
    { currency: "CNY", total: "128.50", granted: "10.00", toppedUp: "118.50" }
  ]
})

const escaped = Model.parseBalancePayload(JSON.stringify({ ok: false, error: "<img src=x onerror=alert(1)>", keySource: "<script>", status: 999 }))
assert.deepEqual(escaped, { ok: false, error: "invalid_response", status: 0, keySource: "none", available: false, balances: [] })

const markedUpCurrency = Model.parseBalancePayload(JSON.stringify({
  ok: true, available: true, keySource: "pi",
  balances: [{ currency: "<img src=x onerror=alert(1)>", total: "1.00", granted: "0", toppedUp: "1.00" }]
}))
assert.equal(markedUpCurrency.ok, false)
assert.equal(markedUpCurrency.error, "invalid_response")
assert.deepEqual(markedUpCurrency.balances, [])

const markedUpAmount = Model.parseBalancePayload(JSON.stringify({
  ok: true, available: true, keySource: "pi",
  balances: [{ currency: "USD", total: "<img src=x>", granted: "0", toppedUp: "1.00" }]
}))
assert.equal(markedUpAmount.ok, false)
assert.deepEqual(markedUpAmount.balances, [])

// Malformed entries are skipped, never passed through; one good entry keeps
// the answer.
const mixed = Model.parseBalancePayload(JSON.stringify({
  ok: true, available: false, keySource: "opencode",
  balances: [
    { currency: "USD", total: "<img src=x>", granted: "0", toppedUp: "0" },
    { currency: "EUR", total: "5.00", granted: "0", toppedUp: "5.00" },
    { currency: "CNY", total: "0.00", granted: "0.00", toppedUp: "0.00" }
  ]
}))
assert.equal(mixed.ok, true)
assert.equal(mixed.available, false)
assert.equal(mixed.balances.length, 1)
assert.equal(mixed.balances[0].currency, "CNY")

assert.equal(Model.parseBalancePayload("not json").ok, false)
assert.equal(Model.parseBalancePayload("").ok, false)
assert.equal(Model.parseBalancePayload(JSON.stringify({ ok: true, available: true, keySource: "pi", balances: [] })).ok, false)
assert.equal(Model.parseBalancePayload(JSON.stringify({ ok: true, available: "yes", keySource: "pi", balances: [{ currency: "USD", total: "1", granted: "0", toppedUp: "1" }] })).ok, false)
assert.equal(Model.parseBalancePayload(JSON.stringify({ ok: false, error: "no_key", keySource: "none" })).error, "no_key")
assert.equal(Model.parseBalancePayload(JSON.stringify({ ok: false, error: "http", status: 503, keySource: "saved" })).status, 503)
assert.equal(Model.parseBalancePayload(JSON.stringify({ ok: false, error: "http", status: 99, keySource: "saved" })).status, 0)

// Amounts: non-negative, bounded, and text only.
for (const bad of ["-1.00", "1e3", "1.234567890", "1000000000001", "1234567890123", "NaN", "1,50"]) {
  const parsed = Model.parseBalancePayload(JSON.stringify({ ok: true, available: true, keySource: "pi", balances: [{ currency: "USD", total: bad, granted: "0", toppedUp: "0" }] }))
  assert.equal(parsed.ok, false, `amount should be rejected: ${bad}`)
}

assert.deepEqual(Model.parseKeyActionPayload(JSON.stringify({ ok: true, keySource: "saved" })), { ok: true, error: "", removed: false })
assert.deepEqual(Model.parseKeyActionPayload(JSON.stringify({ ok: true, removed: true })), { ok: true, error: "", removed: true })
assert.deepEqual(Model.parseKeyActionPayload(JSON.stringify({ ok: false, error: "invalid_key" })), { ok: false, error: "invalid_key", removed: false })
assert.deepEqual(Model.parseKeyActionPayload(JSON.stringify({ ok: false, error: "<img src=x>" })), { ok: false, error: "save_failed", removed: false })
assert.equal(Model.parseKeyActionPayload("").ok, false)

// ---- Selection and money formatting -----------------------------------------

const balances = [
  { currency: "USD", total: "0.00" },
  { currency: "CNY", total: "128.50" }
]
assert.equal(Model.selectPrimaryBalance(balances, "auto").currency, "CNY")
assert.equal(Model.selectPrimaryBalance(balances, "USD").currency, "USD")
assert.equal(Model.selectPrimaryBalance([{ currency: "USD", total: "0.00" }], "CNY").currency, "USD")
assert.equal(Model.selectPrimaryBalance([], "auto"), null)

assert.equal(Model.currencySymbol("USD"), "$")
assert.equal(Model.currencySymbol("CNY"), "¥")
assert.equal(Model.formatMoney("19.60", "USD", (v, d) => v.toFixed(d)), "$19.60")
assert.equal(Model.formatMoney("0.0030", "USD", (v, d) => v.toFixed(d)), "$0.0030")
assert.equal(Model.formatMoney("128.5", "CNY", (v, d) => v.toFixed(d)), "¥128.50")
assert.equal(Model.formatMoney("bad", "USD", (v, d) => v.toFixed(d)), "$0.00")

console.log("model tests passed")
