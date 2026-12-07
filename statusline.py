#!/usr/bin/env python3
"""Agy CLI Statusline (cross-platform, zero external dependencies beyond Python 3)."""

import json
import math
import os
import re
import subprocess
import sys
import tempfile
import time


def _configure_stdio():
    for stream in (sys.stdin, sys.stdout):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


def _shorten_orch_model(name):
    m = re.sub(r"^(?:Gemini\s+4|Gemini|Claude)\s+", "", name, flags=re.IGNORECASE)
    m = re.sub(r"\(Medium\)", "(Med)", m, flags=re.IGNORECASE)
    return m


def _resolve_quota_bucket(quota, window_re, family_re, exclude_re=None):
    if not isinstance(quota, dict):
        return None
    for key, val in quota.items():
        if not isinstance(val, dict):
            continue
        rem = val.get("remaining_fraction")
        if rem is None:
            continue
        if re.search(window_re, key, re.IGNORECASE) and re.search(family_re, key, re.IGNORECASE):
            if exclude_re and re.search(exclude_re, key, re.IGNORECASE):
                continue
            try:
                rem_f = float(rem)
            except (TypeError, ValueError):
                continue
            return {
                "key": key,
                "raw": str(rem),
                "rem": int(math.floor(rem_f * 100.0)),
                "rst": val.get("reset_in_seconds"),
            }
    return None


def _format_reset(sec_val):
    if sec_val is None or sec_val == "":
        return ""
    try:
        sec = int(float(sec_val))
    except (TypeError, ValueError):
        return ""
    if sec <= 0:
        return ""
    d, rem = divmod(sec, 86400)
    h, rem = divmod(rem, 3600)
    m = rem // 60
    if d > 0:
        return f"{d}d {h}h" if h > 0 else f"{d}d"
    if h > 0:
        return f"{h}h {m}m" if m > 0 else f"{h}h"
    if m > 0:
        return f"{m}m"
    return "<1m"


def _draw_bar(pct, size=5):
    filled = int((pct * size) // 100)
    return ("\u2588" * filled) + ("\u2591" * (size - filled))


def _format_cwd(path_str, classic_mode):
    ellipsis = "..." if classic_mode else "\u2026"
    p_norm = path_str.strip().replace("\\", "/")
    while len(p_norm) > 1 and p_norm.endswith("/") and not re.match(r"^[A-Za-z]:/$", p_norm):
        p_norm = p_norm[:-1]

    home_raw = os.environ.get("USERPROFILE") or os.environ.get("HOME") or ""
    home_norm = home_raw.replace("\\", "/").rstrip("/")

    if home_norm and home_norm != "/":
        if p_norm.lower() == home_norm.lower():
            return "~"
        if p_norm.lower().startswith(home_norm.lower() + "/"):
            p_norm = "~" + p_norm[len(home_norm) :]

    if p_norm in ("/", "~"):
        return p_norm

    prefix = ""
    rest = p_norm
    if p_norm.startswith("~/"):
        prefix = "~/"
        rest = p_norm[2:]
    elif re.match(r"^[A-Za-z]:/", p_norm):
        prefix = p_norm[:3]
        rest = p_norm[3:]
    elif p_norm.startswith("/"):
        prefix = "/"
        rest = p_norm[1:]

    parts = [seg for seg in rest.split("/") if seg]
    count = len(parts)
    if count == 0:
        return prefix if (prefix == "/" or re.match(r"^[A-Za-z]:/$", prefix)) else prefix.rstrip("/")
    if count == 1:
        return f"{prefix}{parts[0]}"
    if count == 2:
        return f"{prefix}{parts[0]}/{parts[1]}"
    return f"{ellipsis}/{parts[-2]}/{parts[-1]}"


def _visible_len(text):
    return len(re.sub(r"\x1b\[[0-9;]*m", "", text))


def _load_quota_state(state_file):
    try:
        if os.path.isfile(state_file):
            with open(state_file, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict):
                    return loaded
    except Exception:
        pass
    return {}


def _save_quota_state(state_file, state):
    try:
        state_dir = os.path.dirname(state_file)
        if state_dir:
            os.makedirs(state_dir, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(prefix=".quota-state.", suffix=".tmp", dir=state_dir or ".")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(state, f, separators=(",", ":"))
                f.write("\n")
            os.replace(tmp_path, state_file)
        except Exception:
            try:
                os.unlink(tmp_path)
            except Exception:
                pass
    except Exception:
        pass


def _update_and_project_quota(bucket, session_id, curr_tokens, now_ts, stale_threshold, is_active_turn, state):
    if not bucket:
        return 0, None, False, False

    skey = f"{session_id}:{bucket['key']}"
    entry = state.get(skey) if isinstance(state.get(skey), dict) else {}
    snap_raw = str(entry.get("raw") or "")
    snap_rem = entry.get("rem")
    snap_ts = entry.get("ts")
    snap_tok = int(entry.get("tokens") or 0)
    prev_raw = entry.get("prev_raw")
    prev_rem = entry.get("prev_rem")
    prev_ts = entry.get("prev_ts")
    prev_tok = int(entry.get("prev_tokens") or 0)
    active_ts = entry.get("active_ts")

    need_write = False
    if not snap_raw or snap_raw != bucket["raw"] or not isinstance(snap_ts, (int, float)):
        prev_raw = entry.get("raw")
        prev_rem = snap_rem
        prev_ts = snap_ts
        prev_tok = snap_tok
        snap_raw = bucket["raw"]
        snap_rem = bucket["rem"]
        snap_ts = now_ts
        snap_tok = curr_tokens
        active_ts = now_ts if is_active_turn else None
        need_write = True
    elif is_active_turn:
        if not isinstance(active_ts, (int, float)):
            active_ts = now_ts
            need_write = True
    elif active_ts is not None:
        active_ts = None
        need_write = True

    if need_write:
        state[skey] = {
            "raw": snap_raw,
            "rem": snap_rem,
            "ts": snap_ts,
            "tokens": snap_tok,
            "prev_raw": prev_raw,
            "prev_rem": prev_rem,
            "prev_ts": prev_ts,
            "prev_tokens": prev_tok,
            "active_ts": active_ts,
        }

    age = max(0, int(now_ts - int(active_ts))) if (is_active_turn and isinstance(active_ts, (int, float))) else 0
    eff_rem = bucket["rem"]
    is_proj = False

    if is_active_turn and age >= stale_threshold:
        if isinstance(prev_rem, (int, float)) and isinstance(prev_ts, (int, float)):
            p_rem = int(prev_rem)
            p_ts = int(prev_ts)
            s_ts = int(snap_ts)
            if p_rem > bucket["rem"] and s_ts > p_ts:
                delta_rem = p_rem - bucket["rem"]
                delta_ts = s_ts - p_ts
                drop_time = (delta_rem * age) // delta_ts
                drop_tok = 0
                if snap_tok > prev_tok and curr_tokens > snap_tok:
                    drop_tok = (delta_rem * (curr_tokens - snap_tok)) // (snap_tok - prev_tok)
                drop = max(drop_time, drop_tok)
                if drop > 0:
                    eff_rem = max(0, bucket["rem"] - drop)
                    is_proj = True

    return age, eff_rem, is_proj, need_write


def main():
    _configure_stdio()
    try:
        raw = sys.stdin.read()
    except Exception:
        return 0
    if not raw or not raw.strip():
        return 0
    try:
        data = json.loads(raw)
    except Exception:
        return 0
    if not isinstance(data, dict):
        return 0

    home_dir = os.environ.get("USERPROFILE") or os.environ.get("HOME") or os.path.expanduser("~")
    default_cache = (
        os.path.join(os.environ["LOCALAPPDATA"], "agy-statusline", "cache")
        if os.environ.get("LOCALAPPDATA")
        else os.path.join(home_dir, ".cache", "agy-statusline")
    )
    cache_dir = os.environ.get("AGY_CACHE_DIR") or default_cache
    debug_file = os.environ.get("AGY_STATUSLINE_DEBUG_FILE") or os.path.join(cache_dir, "payloads.jsonl")
    debug_flag = os.environ.get("AGY_STATUSLINE_DEBUG_FLAG") or os.path.join(os.path.dirname(debug_file), "debug.on")
    settings_file = os.environ.get("AGY_SETTINGS_FILE") or os.path.join(home_dir, ".gemini", "antigravity-cli", "settings.json")
    classic_mode = os.environ.get("AGY_CLASSIC_MODE") == "1"

    if os.environ.get("AGY_STATUSLINE_DEBUG") == "1" or os.path.isfile(debug_flag):
        try:
            os.makedirs(os.path.dirname(debug_file), exist_ok=True)
            ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            with open(debug_file, "a", encoding="utf-8") as df:
                df.write(json.dumps({"ts": ts, "payload": data}, separators=(",", ":")) + "\n")
        except Exception:
            pass

    agent_state = str(data.get("agent_state") or "idle")
    model_obj = data.get("model") if isinstance(data.get("model"), dict) else {}
    model = str(model_obj.get("display_name") or "unknown")
    permission_mode = str(data.get("permission_mode") or data.get("cycle_mode") or "")

    ctx_obj = data.get("context_window") if isinstance(data.get("context_window"), dict) else {}
    try:
        ctx_pct = int(math.floor(float(ctx_obj.get("used_percentage") or 0)))
    except (TypeError, ValueError):
        ctx_pct = 0

    vcs_obj = data.get("vcs") if isinstance(data.get("vcs"), dict) else {}
    git_branch = str(vcs_obj.get("branch") or "")
    git_dirty = bool(vcs_obj.get("dirty") is True or str(vcs_obj.get("dirty")).lower() == "true")

    ws_obj = data.get("workspace") if isinstance(data.get("workspace"), dict) else {}
    cwd = str(data.get("cwd") or ws_obj.get("current_dir") or "")

    if not git_branch and cwd and cwd != "null":
        try:
            r_tree = subprocess.run(
                ["git", "--no-optional-locks", "-C", cwd, "rev-parse", "--is-inside-work-tree"],
                capture_output=True,
                text=True,
                timeout=0.8,
            )
            if r_tree.returncode == 0 and r_tree.stdout.strip() == "true":
                r_br = subprocess.run(
                    ["git", "--no-optional-locks", "-C", cwd, "branch", "--show-current"],
                    capture_output=True,
                    text=True,
                    timeout=0.8,
                )
                git_branch = r_br.stdout.strip()
                if not git_branch:
                    r_sha = subprocess.run(
                        ["git", "--no-optional-locks", "-C", cwd, "rev-parse", "--short", "HEAD"],
                        capture_output=True,
                        text=True,
                        timeout=0.8,
                    )
                    git_branch = r_sha.stdout.strip()
                r_st = subprocess.run(
                    ["git", "--no-optional-locks", "-C", cwd, "status", "--porcelain", "-uno"],
                    capture_output=True,
                    text=True,
                    timeout=0.8,
                )
                git_dirty = bool(r_st.stdout.strip())
        except Exception:
            pass

    try:
        term_width = int(data.get("terminal_width") or 80)
        if term_width <= 0:
            term_width = 80
    except (TypeError, ValueError):
        term_width = 80

    try:
        task_count = int(data.get("task_count") or 0)
    except (TypeError, ValueError):
        task_count = 0

    subagents = data.get("subagents") if isinstance(data.get("subagents"), list) else []
    subagent_count = sum(
        1 for sa in subagents if isinstance(sa, dict) and sa.get("status") in ("running", "active")
    )

    quota_model = model
    if re.match(r"^[Oo]rchestrator", model):
        orch_payload = data.get("orchestrator") if isinstance(data.get("orchestrator"), dict) else {}
        orch_planner = str(orch_payload.get("planner") or "")
        orch_executor = str(orch_payload.get("executor") or "")

        if (not orch_planner or not orch_executor) and os.path.isfile(settings_file):
            try:
                with open(settings_file, "r", encoding="utf-8") as sf:
                    s_data = json.load(sf)
                    s_orch = s_data.get("orchestrator") if isinstance(s_data.get("orchestrator"), dict) else {}
                    if not orch_planner:
                        orch_planner = str(s_orch.get("planner") or "")
                    if not orch_executor:
                        orch_executor = str(s_orch.get("executor") or "")
            except Exception:
                pass

        if orch_planner and orch_executor:
            arrow = "->" if classic_mode else "\u2192"
            model = f"Orch: {_shorten_orch_model(orch_planner)} {arrow} {_shorten_orch_model(orch_executor)}"
            quota_model = orch_planner if permission_mode.lower() == "plan" else orch_executor

    quota_obj = data.get("quota") if isinstance(data.get("quota"), dict) else {}
    if re.search(r"argon", quota_model, re.IGNORECASE):
        bucket_5h = _resolve_quota_bucket(quota_obj, r"5h$", r"argon")
        bucket_wk = _resolve_quota_bucket(quota_obj, r"(weekly|7d|wk)$", r"argon")
        if not bucket_5h and not bucket_wk:
            bucket_5h = _resolve_quota_bucket(quota_obj, r"5h$", r"^gemini", r"argon")
            bucket_wk = _resolve_quota_bucket(quota_obj, r"(weekly|7d|wk)$", r"^gemini", r"argon")
        elif not bucket_wk:
            bucket_wk = _resolve_quota_bucket(quota_obj, r"(weekly|7d|wk)$", r"^gemini", r"argon")
    elif re.search(r"(gemini|carbon|hydrogen|neon)", quota_model, re.IGNORECASE):
        bucket_5h = _resolve_quota_bucket(quota_obj, r"5h$", r"^gemini", r"argon")
        bucket_wk = _resolve_quota_bucket(quota_obj, r"(weekly|7d|wk)$", r"^gemini", r"argon")
    else:
        bucket_5h = _resolve_quota_bucket(quota_obj, r"5h$", r"^3p", r"argon|gemini")
        bucket_wk = _resolve_quota_bucket(quota_obj, r"(weekly|7d|wk)$", r"^3p", r"argon|gemini")

    session_id = str(data.get("session_id") or "default")
    try:
        curr_tokens = int(math.floor(float(ctx_obj.get("total_input_tokens") or 0) + float(ctx_obj.get("total_output_tokens") or 0)))
    except (TypeError, ValueError):
        curr_tokens = 0

    try:
        now_ts = int(os.environ["AGY_STATUSLINE_NOW"]) if os.environ.get("AGY_STATUSLINE_NOW") else int(time.time())
    except (TypeError, ValueError):
        now_ts = int(time.time())

    try:
        stale_threshold = int(os.environ.get("AGY_QUOTA_STALE_SECONDS") or 120)
    except (TypeError, ValueError):
        stale_threshold = 120

    state_file = os.environ.get("AGY_QUOTA_STATE_FILE") or os.path.join(cache_dir, "quota-state.json")
    is_active_turn = agent_state in ("thinking", "working", "running")

    quota_state = _load_quota_state(state_file) if (bucket_5h or bucket_wk) else {}
    q5_age, q5_eff, q5_proj, q5_dirty = _update_and_project_quota(
        bucket_5h, session_id, curr_tokens, now_ts, stale_threshold, is_active_turn, quota_state
    )
    qwk_age, qwk_eff, qwk_proj, qwk_dirty = _update_and_project_quota(
        bucket_wk, session_id, curr_tokens, now_ts, stale_threshold, is_active_turn, quota_state
    )
    if q5_dirty or qwk_dirty:
        _save_quota_state(state_file, quota_state)

    C_RESET = "\x1b[0m"
    C_BLINK = "\x1b[5m"
    C_FG_READY = "\x1b[38;2;183;204;133m"
    C_FG_THINKING = "\x1b[38;2;229;192;123m"
    C_FG_WORKING = "\x1b[38;2;97;175;239m"
    C_FG_AGY = "\x1b[38;2;198;120;221m"
    C_FG_DIM = "\x1b[38;5;238m"
    C_FG_GRAY = "\x1b[38;5;245m"
    C_FG_WARN = "\x1b[38;5;214m"
    C_FG_CRIT = "\x1b[38;5;196m"
    DIV = " | "

    if classic_mode:
        ICON_IDLE, ICON_THINK, ICON_WORK, ICON_BLOCK = "[IDLE]", "[THINK]", "[RUN]", "[BLOCK]"
        ICON_MODEL, ICON_CWD, ICON_GIT, ICON_DIRTY = "[MDL]", "[DIR]", "[GIT]", "*"
        ICON_CTX, ICON_SUB, ICON_TSK, ICON_RST, ICON_STALE = "[CTX]", "[SUB]", "[TSK]", " ", "~"
    else:
        ICON_IDLE = ICON_THINK = ICON_WORK = ICON_BLOCK = "\u25cf"
        ICON_MODEL, ICON_CWD, ICON_GIT, ICON_DIRTY = "\u25c6", "\u25aa", "git:", "*"
        ICON_CTX, ICON_SUB, ICON_TSK, ICON_RST, ICON_STALE = "ctx", "sub:", "tsk:", "\u00b7", "~"

    segments = []
    if agent_state in ("idle", "ready"):
        segments.append(f"{C_FG_DIM}{ICON_IDLE}{C_RESET}")
    elif agent_state == "thinking":
        segments.append(f"{C_BLINK}{C_FG_THINKING}{ICON_THINK}{C_RESET}")
    elif agent_state in ("working", "running"):
        segments.append(f"{C_BLINK}{C_FG_READY}{ICON_WORK}{C_RESET}")
    elif agent_state == "blocked":
        segments.append(f"{C_BLINK}{C_FG_CRIT}{ICON_BLOCK}{C_RESET}")
    else:
        segments.append(f"{C_FG_DIM}{ICON_IDLE}{C_RESET}")

    segments.append(f"{C_FG_AGY}Agy CLI{C_RESET}")
    segments.append(f"{C_FG_WORKING}{ICON_MODEL} {model}{C_RESET}")

    if cwd and cwd != "null":
        segments.append(f"{C_FG_GRAY}{ICON_CWD} {_format_cwd(cwd, classic_mode)}{C_RESET}")

    if git_branch and git_branch != "null":
        if git_dirty:
            segments.append(f"{C_FG_GRAY}{ICON_GIT} {git_branch} {C_FG_WARN}{ICON_DIRTY}{C_RESET}")
        else:
            segments.append(f"{C_FG_GRAY}{ICON_GIT} {git_branch}{C_RESET}")

    ctx_color = C_FG_CRIT if ctx_pct >= 90 else (C_FG_WARN if ctx_pct >= 75 else C_FG_GRAY)
    segments.append(f"{C_FG_GRAY}{ICON_CTX}: {ctx_color}{_draw_bar(ctx_pct, 5)} {ctx_pct}%{C_RESET}")

    if subagent_count > 0 or task_count > 0:
        parts = []
        if subagent_count > 0:
            parts.append(f"{ICON_SUB} {subagent_count}")
        if task_count > 0:
            parts.append(f"{ICON_TSK} {task_count}")
        segments.append(f"{C_FG_THINKING}{' '.join(parts)}{C_RESET}")

    if bucket_5h:
        q5_val = q5_eff if q5_eff is not None else bucket_5h["rem"]
        q5_pref = "~" if q5_proj else ""
        q5_col = C_FG_CRIT if q5_val <= 15 else (C_FG_WARN if q5_val <= 40 else C_FG_READY)
        q5_s = f"{C_FG_GRAY}5H: {q5_col}{q5_pref}{q5_val}%{C_RESET}"
        if is_active_turn and q5_age >= stale_threshold:
            sf = _format_reset(q5_age)
            if sf:
                q5_s += f"{C_FG_WARN} {ICON_STALE}{sf}{C_RESET}"
        rf = _format_reset(bucket_5h["rst"])
        if rf:
            q5_s += f"{C_FG_GRAY} {ICON_RST} {rf}{C_RESET}"
        segments.append(q5_s)
    elif bucket_wk:
        segments.append(f"{C_FG_GRAY}5H: N/A{C_RESET}")

    if bucket_wk:
        qwk_val = qwk_eff if qwk_eff is not None else bucket_wk["rem"]
        qwk_pref = "~" if qwk_proj else ""
        qwk_col = C_FG_CRIT if qwk_val <= 15 else (C_FG_WARN if qwk_val <= 40 else C_FG_READY)
        qwk_s = f"{C_FG_GRAY}7D: {qwk_col}{qwk_pref}{qwk_val}%{C_RESET}"
        if is_active_turn and qwk_age >= stale_threshold:
            sf = _format_reset(qwk_age)
            if sf:
                qwk_s += f"{C_FG_WARN} {ICON_STALE}{sf}{C_RESET}"
        rf = _format_reset(bucket_wk["rst"])
        if rf:
            qwk_s += f"{C_FG_GRAY} {ICON_RST} {rf}{C_RESET}"
        segments.append(qwk_s)

    if not bucket_5h and not bucket_wk:
        segments.append(f"{C_FG_GRAY}N/A{C_RESET}")

    out_lines = []
    curr_line = ""
    curr_len = 0
    div_len = len(DIV)
    for seg in segments:
        seg_len = _visible_len(seg)
        if curr_len == 0:
            curr_line = seg
            curr_len = seg_len
        elif curr_len + div_len + seg_len > term_width:
            out_lines.append(curr_line)
            curr_line = seg
            curr_len = seg_len
        else:
            curr_line += f"{C_FG_GRAY}{DIV}{C_RESET}{seg}"
            curr_len += div_len + seg_len
    if curr_line:
        out_lines.append(curr_line)

    sys.stdout.write("\n".join(out_lines) + "\n")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
