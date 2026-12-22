# DeepSeek Balance

An Omarchy bar widget for DeepSeek API users. It shows:

- **Peak or off-peak now** — computed locally from DeepSeek's published UTC schedule: peak is **01:00–04:00** and **06:00–10:00 UTC, Monday–Friday, excluding Chinese public holidays**. Everything else, including weekends and Chinese public holidays in full, is off-peak at half the peak rate.
- **Current prepaid balance** — from `GET https://api.deepseek.com/user/balance`, including total, granted, and topped-up amounts, and whether the balance still covers API calls (`is_available`).

The bar reads just the balance (`$19.60`) beside the DeepSeek logo, at the clock's font size. The logo is brand blue during off-peak and red (`#ED5B5A`) during peak; the popup's header logo follows the same color. Left click opens the detail popup; right click refreshes immediately. A vertical bar shows the color-changing logo alone, with the details in the popup and tooltip.

## Popup

- Live peak/off-peak status, reason (outside hours, weekend, or the named Chinese public holiday), and a countdown to the next pricing boundary.
- A 24-hour UTC timeline showing the two peak windows and the current time marker.
- All balance currencies DeepSeek returns (USD and/or CNY), with granted and topped-up breakdown, availability, and last update time. A failed later refresh keeps the last good balance visible with the error.
- API key source, with controls to save a different key for this widget or forget the saved key.
- The complete schedule reference.

## API key lookup

The helper checks these sources in order and uses the first valid key:

1. `~/.config/omarchy/deepseek-api-key` — saved from the popup with owner-only permissions (`0600`).
2. `DEEPSEEK_API_KEY` in the environment.
3. Read-only, when **Read DeepSeek keys saved by pi, omp, OpenCode, or DeepSeek Harness** is enabled (the default): the same credential locations Omarchy's built-in DeepSeek collector reads — pi and omp `auth.json`, OpenCode's credential table / legacy `auth.json`, and DeepSeek Harness `.credentials.yaml` / `.env`.

The popup shows which source is in use. Saving a key in the widget overrides the external sources; **Forget** removes only the widget's own key file, after which lookup falls back to the remaining sources. Turn off `readStoredKeys` in the widget settings to restrict lookup to the widget's saved key and `DEEPSEEK_API_KEY` only.

The key is sent only to the fixed HTTPS endpoint `https://api.deepseek.com/user/balance`, never placed in argv, process output, logs, or error text. Redirects are refused so the authorization header cannot be forwarded to another host. A saved key is written atomically via a temporary file and never follows a symlink. `python3` (standard library only) is used for the helper.

## Network and refresh

- The balance is fetched on widget start, when the popup is opened if the last check is older than 15 seconds, and every **900 seconds** by default (`autoRefresh: true`, `refreshIntervalSec: 900`).
- Set `autoRefresh` to `false` to stop background checks; the popup refresh button and right-click still work. `refreshIntervalSec` accepts 60–3600 seconds.
- Transient network failures retry after 60 seconds while auto-refresh is on; other failures wait for the next refresh or a click.
- Responses are capped at 64 KiB, parsed as JSON, and strictly validated (currency must be `USD` or `CNY`; amounts must be non-negative decimals in range). The QML validates the helper's output again before anything reaches a `Text`, tooltip, or label. Every plugin-owned `Text` uses `Text.PlainText`.
- `omarchy bar set avokad.deepseek currency USD` (or `CNY`) forces the bar's displayed currency when both are returned; `auto` (default) shows the first funded currency.

## Peak/off-peak calendar

The bundled Chinese public holiday breaks come from the State Council General Office notices:

- 2026: 国办发明电〔2025〕7号 — <https://www.gov.cn/zhengce/zhengceku/202511/content_7047091.htm> (Jan 1–3, Feb 15–23, Apr 4–6, May 1–5, Jun 19–21, Sep 25–27, Oct 1–7)
- 2027: 国办发明电〔2026〕10号 — <https://www.gov.cn/zhengce/content/202611/content_7085101.htm> (Jan 1–3, Feb 5–13, Apr 3–5, May 1–5, Jun 9, Sep 15, Oct 1–7)

Make-up working weekends remain weekends and are therefore off-peak under DeepSeek's weekend rule. Pricing rule source: <https://api-docs.deepseek.com/quick_start/pricing>. When the State Council publishes the next year's holiday arrangement, add its ranges to `HOLIDAY_RANGES` in `Model.js`; days outside the bundled years fall back to the weekday/weekend rule.

## Settings

Declared in `manifest.json`:

| Key | Default | Meaning |
|---|---|---|
| `autoRefresh` | `true` | Background balance checks |
| `refreshIntervalSec` | `900` | Seconds between automatic checks (60–3600) |
| `readStoredKeys` | `true` | Also read keys saved by pi, omp, OpenCode, or DeepSeek Harness (read-only) |
| `currency` | `"auto"` | `auto`, `USD`, or `CNY` for the bar amount |

## Files

| File | Purpose |
|---|---|
| `BarWidget.qml` | Bar button, state, timers, helper processes, IPC |
| `PopupContent.qml` | Popup layout built on the shell's `PopupCard` |
| `Model.js` | Pure UTC schedule, countdown, payload validation and formatting helpers |
| `deepseek_balance.py` | Key lookup/save/forget and the balance request |
| `i18n/en.json` | Plugin strings (other Omarchy languages fall back to English) |
| `tests/` | Offline Node and Python tests |

## Checks

From this folder:

```bash
omarchy plugin validate .
omarchy agent look plugin . \
  --set 'balances=[{"currency":"USD","total":"19.60","granted":"0.00","toppedUp":"19.60"}]' \
  --set balanceAvailable=true --set keySource=pi --out /tmp/deepseek.png
node tests/model.test.js
python3 -B tests/helper_test.py
```

`ShellIpc` target `avokad.deepseek` exposes `refresh`, `open`, `close`, and `toggle`:

```bash
omarchy-shell avokad.deepseek refresh
omarchy-shell avokad.deepseek toggle
```
