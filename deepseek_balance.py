#!/usr/bin/python3
"""Balance helper for the avokad.deepseek Omarchy bar widget.

Commands:
  deepseek_balance.py balance [allow_stored_keys]
      Read a DeepSeek API key, call GET https://api.deepseek.com/user/balance
      and print a small, validated JSON object. The key never appears in the
      output, argv, or error strings.
  deepseek_balance.py save-key
      Read a key from stdin and save it atomically at 0600 in
      ~/.config/omarchy/deepseek-api-key.
  deepseek_balance.py forget-key
      Remove the key saved for this widget (never touches env or other apps).

Key lookup order:
  1. the widget's own saved key file
  2. DEEPSEEK_API_KEY from the environment
  3. when allowed: pi, omp, OpenCode, then DeepSeek Harness credential stores,
     read-only, using the same locations Omarchy's DeepSeek collector uses.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import sqlite3
import sys
import tempfile
import urllib.error
import urllib.request
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any

API_URL = "https://api.deepseek.com/user/balance"
MAX_BODY = 65536
MAX_KEY_INPUT = 4096
MAX_CREDENTIAL_FILE = 1048576
TIMEOUT_SECONDS = 12
MAX_AMOUNT = Decimal("1000000000000")
AMOUNT_RE = re.compile(r"^\d{1,12}(?:\.\d{1,8})?$")
CURRENCIES = ("CNY", "USD")


class BalanceError(Exception):
    def __init__(self, code: str, status: int = 0) -> None:
        super().__init__(code)
        self.code = code
        self.status = status


def emit(payload: dict[str, Any]) -> None:
    # Compact JSON on stdout; diagnostics are never mixed in.
    sys.stdout.write(json.dumps(payload, separators=(",", ":"), ensure_ascii=True) + "\n")
    sys.stdout.flush()
    raise SystemExit(0)


def config_home() -> Path:
    raw = os.environ.get("XDG_CONFIG_HOME", "").strip()
    return Path(raw).expanduser() if raw else Path.home() / ".config"


def data_home() -> Path:
    raw = os.environ.get("XDG_DATA_HOME", "").strip()
    return Path(raw).expanduser() if raw else Path.home() / ".local" / "share"


def key_file() -> Path:
    return config_home() / "omarchy" / "deepseek-api-key"


# ----------------------------------------------------------------- credentials


def normalize_key(raw: Any) -> str:
    if not isinstance(raw, str):
        return ""
    value = raw.strip()
    if len(value) < 8 or len(value) > 512:
        return ""
    # Printable ASCII without whitespace. API keys never span lines or carry
    # shell control characters, and rejecting them keeps header injection out.
    if any(ord(ch) < 33 or ord(ch) > 126 for ch in value):
        return ""
    return value


def read_saved_key() -> str:
    path = key_file()
    try:
        if path.is_symlink() or not path.is_file():
            return ""
        if path.stat().st_size > MAX_KEY_INPUT:
            return ""
        raw = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return ""
    return normalize_key(raw)


def read_json(path: Path, limit: int = MAX_CREDENTIAL_FILE) -> Any:
    try:
        if path.is_symlink() or not path.is_file():
            return None
        if path.stat().st_size > limit:
            return None
        with path.open("r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, UnicodeError, ValueError):
        return None


def read_json_key(path: Path, provider: str) -> str:
    parsed = read_json(path)
    if not isinstance(parsed, dict):
        return ""
    entry = parsed.get(provider)
    if isinstance(entry, dict):
        entry = entry.get("key") or entry.get("apiKey") or entry.get("api_key")
    key = entry.strip() if isinstance(entry, str) else ""
    # Only a literal key is taken; pi/omp $VAR or !command entries are resolved
    # by those tools and are not keys we can send.
    return "" if key.startswith(("!", "$")) else normalize_key(key)


def opencode_db() -> Path:
    root = data_home() / "opencode"
    configured = os.environ.get("OPENCODE_DB", "").strip()
    if configured:
        path = Path(configured).expanduser()
        return path if path.is_absolute() else root / path
    normal = root / "opencode.db"
    legacy = root / "opencode-v2.db"
    return legacy if not normal.is_file() and legacy.is_file() else normal


def opencode_credential_key() -> str:
    """Active DeepSeek key in OpenCode's credential table, read-only."""
    path = opencode_db()
    if not path.is_file():
        return ""
    try:
        with contextlib.closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=2)) as conn:
            row = conn.execute(
                "SELECT value FROM credential WHERE integration_id = ? AND active = 1 ORDER BY time_updated DESC LIMIT 1",
                ("deepseek",),
            ).fetchone()
    except sqlite3.Error:
        return ""
    if not row:
        return ""
    try:
        value = json.loads(row[0])
    except (TypeError, ValueError):
        return ""
    if not isinstance(value, dict) or value.get("type") != "key":
        return ""
    return normalize_key(value.get("key"))


def unquote_yaml_scalar(value: str) -> str:
    value = value.strip()
    if value[:1] in ("'", '"'):
        end = value.find(value[0], 1)
        return value[1:end] if end > 0 else ""
    return value.split(" #", 1)[0].strip()


def dsh_home() -> Path:
    configured = os.environ.get("DSH_HOME", "").strip()
    return Path(configured).expanduser() if configured else Path.home() / ".dsh"


def read_dsh_credentials_key() -> str:
    path = dsh_home() / ".credentials.yaml"
    try:
        if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_CREDENTIAL_FILE:
            return ""
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return ""
    section = ""
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line[0].isspace():
            section = line.split(":", 1)[0].strip()
            if section == "DEEPSEEK_API_KEY":
                return normalize_key(unquote_yaml_scalar(line.split(":", 1)[1]))
            continue
        if section == "refs":
            name, _, value = line.strip().partition(":")
            if name.strip() == "DEEPSEEK_API_KEY":
                return normalize_key(unquote_yaml_scalar(value))
    return ""


def read_dotenv_key() -> str:
    path = dsh_home() / ".env"
    try:
        if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_CREDENTIAL_FILE:
            return ""
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return ""
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("export "):
            line = line[len("export "):].strip()
        name, sep, value = line.partition("=")
        if sep and name.strip() == "DEEPSEEK_API_KEY":
            return normalize_key(unquote_yaml_scalar(value))
    return ""


def pi_agent_dir() -> Path:
    configured = os.environ.get("PI_CODING_AGENT_DIR", "").strip()
    return Path(configured).expanduser() if configured else Path.home() / ".pi" / "agent"


def find_key(allow_stored: bool = True) -> tuple[str, str]:
    saved = read_saved_key()
    if saved:
        return saved, "saved"

    env_key = normalize_key(os.environ.get("DEEPSEEK_API_KEY", ""))
    if env_key:
        return env_key, "env"

    if not allow_stored:
        return "", "none"

    for source, read in (
        ("pi", lambda: read_json_key(pi_agent_dir() / "auth.json", "deepseek")),
        ("omp", lambda: read_json_key(Path.home() / ".omp" / "agent" / "auth.json", "deepseek")),
        ("opencode", opencode_credential_key),
        ("opencode", lambda: read_json_key(data_home() / "opencode" / "auth.json", "deepseek")),
        ("dsh", read_dsh_credentials_key),
        ("dsh", read_dotenv_key),
    ):
        key = read()
        if key:
            return key, source
    return "", "none"


def save_key(raw: str) -> bool:
    key = normalize_key(raw)
    if not key:
        return False
    path = key_file()
    parent = path.parent
    try:
        parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        if path.exists() and path.is_dir() and not path.is_symlink():
            return False
        # mkstemp creates a fresh regular file at 0600 without following any
        # symlink squatting on the destination; os.replace swaps it atomically.
        fd, temp_name = tempfile.mkstemp(prefix=".deepseek-api-key.", dir=str(parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                fd = -1
                handle.write(key + "\n")
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp_name, path)
            os.chmod(path, 0o600)
        except BaseException:
            if fd >= 0:
                with contextlib.suppress(OSError):
                    os.close(fd)
            with contextlib.suppress(OSError):
                os.unlink(temp_name)
            raise
    except OSError:
        return False
    return True


def forget_key() -> bool:
    path = key_file()
    try:
        if path.is_symlink() or path.is_file():
            path.unlink()
            return True
    except OSError:
        return False
    return False


# --------------------------------------------------------------------- balance


def money(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("amount is not a string")
    text = value.strip()
    if len(text) == 0 or len(text) > 32 or not AMOUNT_RE.fullmatch(text):
        raise ValueError("bad amount")
    try:
        amount = Decimal(text)
    except InvalidOperation as error:
        raise ValueError("bad amount") from error
    if not amount.is_finite() or amount < 0 or amount > MAX_AMOUNT:
        raise ValueError("amount out of range")
    return format(amount, "f")


def validate_balance_payload(payload: Any) -> dict[str, Any]:
    if not isinstance(payload, dict):
        raise ValueError("payload is not an object")
    available = payload.get("is_available")
    if not isinstance(available, bool):
        raise ValueError("missing is_available")
    infos = payload.get("balance_infos")
    if not isinstance(infos, list) or len(infos) == 0 or len(infos) > 16:
        raise ValueError("missing balance_infos")

    balances: list[dict[str, str]] = []
    seen: set[str] = set()
    for info in infos:
        if not isinstance(info, dict):
            continue
        currency = info.get("currency")
        if not isinstance(currency, str):
            continue
        currency = currency.strip().upper()
        if currency not in CURRENCIES or currency in seen:
            continue
        try:
            total = money(info.get("total_balance"))
            granted = money(info.get("granted_balance", "0.00"))
            topped_up = money(info.get("topped_up_balance", "0.00"))
        except ValueError:
            continue
        seen.add(currency)
        balances.append({"currency": currency, "total": total, "granted": granted, "toppedUp": topped_up})
        if len(balances) >= 4:
            break
    if not balances:
        raise ValueError("no readable balances")
    return {"available": available, "balances": balances}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # A redirect would carry the Authorization header to whatever host it names.
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # type: ignore[override]
        return None


def fetch_balance(key: str) -> dict[str, Any]:
    request = urllib.request.Request(
        API_URL,
        headers={
            "Authorization": "Bearer " + key,
            "Accept": "application/json",
            "User-Agent": "omarchy-deepseek-widget/1.0",
        },
        method="GET",
    )
    opener = urllib.request.build_opener(NoRedirect())
    try:
        with opener.open(request, timeout=TIMEOUT_SECONDS) as response:
            status = getattr(response, "status", 200)
            if status != 200:
                raise BalanceError("http", int(status))
            length = response.headers.get("Content-Length", "")
            if length.isdigit() and int(length) > MAX_BODY:
                raise BalanceError("too_large")
            raw = response.read(MAX_BODY + 1)
    except BalanceError:
        raise
    except urllib.error.HTTPError as error:
        code = int(error.code)
        with contextlib.suppress(Exception):
            error.close()
        if code in (401, 403):
            raise BalanceError("auth", code) from None
        if code == 429:
            raise BalanceError("rate_limit", code) from None
        if 300 <= code < 400:
            raise BalanceError("invalid_response", code) from None
        raise BalanceError("http", code) from None
    except (urllib.error.URLError, TimeoutError, OSError):
        raise BalanceError("network") from None

    if len(raw) > MAX_BODY:
        raise BalanceError("too_large")
    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeError, ValueError):
        raise BalanceError("invalid_response") from None
    try:
        return validate_balance_payload(payload)
    except ValueError:
        raise BalanceError("invalid_response") from None


def run_balance(allow_stored: bool) -> None:
    key, source = find_key(allow_stored)
    if not key:
        emit({"ok": False, "error": "no_key", "keySource": "none"})
    try:
        result = fetch_balance(key)
    except BalanceError as error:
        failure: dict[str, Any] = {"ok": False, "error": error.code, "keySource": source}
        if error.status:
            failure["status"] = error.status
        emit(failure)
    except Exception:
        # Never echo exception text here: keep the key and untrusted response
        # details out of the widget's output.
        emit({"ok": False, "error": "internal", "keySource": source})
    emit({
        "ok": True,
        "available": result["available"],
        "balances": result["balances"],
        "keySource": source,
    })


def run_save_key() -> None:
    raw = sys.stdin.read(MAX_KEY_INPUT + 1)
    if len(raw) > MAX_KEY_INPUT or not save_key(raw):
        emit({"ok": False, "error": "invalid_key"})
    emit({"ok": True, "keySource": "saved"})


def run_forget_key() -> None:
    emit({"ok": True, "removed": forget_key()})


def main(argv: list[str]) -> None:
    action = argv[1] if len(argv) > 1 else "balance"
    if action == "balance":
        allow_stored = True
        if len(argv) > 2:
            allow_stored = argv[2].strip().lower() not in ("0", "false", "no", "off")
        run_balance(allow_stored)
    if action == "save-key":
        run_save_key()
    if action == "forget-key":
        run_forget_key()
    emit({"ok": False, "error": "save_failed"})


if __name__ == "__main__":
    main(sys.argv)
