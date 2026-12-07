#!/usr/bin/env bash

set -Eeuo pipefail

# --- 1. Dependencies Check ---
if ! command -v jq >/dev/null 2>&1; then
    printf "jq not found\n"
    exit 0
fi

# --- 2. Read JSON payload ---
if ! json_payload=$(cat); then
    exit 0
fi

# Ensure it's not empty
if [[ -z "$json_payload" ]]; then
    exit 0
fi

# --- 2b. Optional payload capture (opt-in via AGY_STATUSLINE_DEBUG=1 or debug.on sentinel) ---
# Appends {ts, payload} as one JSONL line. Failures never affect rendering.
AGY_CACHE_DIR="${AGY_CACHE_DIR:-$HOME/.cache/agy-statusline}"
AGY_DEBUG_FILE="${AGY_STATUSLINE_DEBUG_FILE:-$AGY_CACHE_DIR/payloads.jsonl}"
AGY_DEBUG_FLAG="${AGY_STATUSLINE_DEBUG_FLAG:-$(dirname "$AGY_DEBUG_FILE")/debug.on}"
AGY_SETTINGS_FILE="${AGY_SETTINGS_FILE:-$HOME/.gemini/antigravity-cli/settings.json}"

capture_payload() {
    local file="$AGY_DEBUG_FILE"
    local line
    mkdir -p "$(dirname "$file")" 2>/dev/null || return 0
    line=$(printf "%s" "$json_payload" | jq -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{ts: $ts, payload: .}' 2>/dev/null) || return 0
    printf "%s\n" "$line" >> "$file" 2>/dev/null || return 0
}

if [[ "${AGY_STATUSLINE_DEBUG:-0}" == "1" || -f "$AGY_DEBUG_FLAG" ]]; then
    capture_payload || true
fi

# --- 3. Extract JSON Fields & Candidate Quota Buckets (single jq pass) ---
declare -a payload_fields=()
mapfile -t payload_fields < <(printf "%s" "$json_payload" | jq -r '
    def clean: tostring | gsub("[\r\n]+"; " ");
    def bucket($win; $fam; $exc):
        ((.quota // {}) | to_entries
        | map(select(
            (.key | test($win; "i")) and
            (.key | test($fam; "i")) and
            (($exc == "") or ((.key | test($exc; "i")) | not)) and
            (.value.remaining_fraction != null)
          ))
        | first // null) as $b
        | if $b == null then "" else
            "\($b.key | clean)\t\($b.value.remaining_fraction)\t\((($b.value.remaining_fraction * 100) | floor))\t\($b.value.reset_in_seconds // "")"
          end;
    ((.agent_state // "idle") | clean),
    ((.model.display_name // "unknown") | clean),
    ((.permission_mode // .cycle_mode // "") | clean),
    ((.context_window.used_percentage // 0 | floor) | tostring),
    ((.vcs?.branch? // "") | clean),
    ((.vcs?.dirty? // false) | tostring),
    ((.cwd // .workspace.current_dir // "") | clean),
    ((.terminal_width // 80) | tostring),
    ((.task_count // 0) | tostring),
    (([ .subagents[]? | select(.status == "running" or .status == "active") ] | length) | tostring),
    ((.session_id // "default") | clean),
    ((((.context_window.total_input_tokens // 0) + (.context_window.total_output_tokens // 0)) | floor) | tostring),
    (if (.orchestrator? | type) == "object" then ((.orchestrator.planner // "") | clean) else "" end),
    (if (.orchestrator? | type) == "object" then ((.orchestrator.executor // "") | clean) else "" end),
    bucket("5h$"; "argon"; ""),
    bucket("(weekly|7d|wk)$"; "argon"; ""),
    bucket("5h$"; "^gemini"; "argon"),
    bucket("(weekly|7d|wk)$"; "^gemini"; "argon"),
    bucket("5h$"; "^3p"; "argon|gemini"),
    bucket("(weekly|7d|wk)$"; "^3p"; "argon|gemini")
' 2>/dev/null || true)

if (( ${#payload_fields[@]} < 20 )); then
    exit 0
fi

agent_state="${payload_fields[0]}"
model="${payload_fields[1]}"
permission_mode="${payload_fields[2]}"
ctx_pct="${payload_fields[3]}"
git_branch="${payload_fields[4]}"
git_dirty="${payload_fields[5]}"
cwd="${payload_fields[6]}"
term_width="${payload_fields[7]}"
task_count="${payload_fields[8]}"
subagent_count="${payload_fields[9]}"
session_id="${payload_fields[10]}"
curr_tokens="${payload_fields[11]}"
orch_planner="${payload_fields[12]}"
orch_executor="${payload_fields[13]}"
argon_5h="${payload_fields[14]}"
argon_wk="${payload_fields[15]}"
gemini_5h="${payload_fields[16]}"
gemini_wk="${payload_fields[17]}"
thirdp_5h="${payload_fields[18]}"
thirdp_wk="${payload_fields[19]}"

run_git() {
    if command -v timeout >/dev/null 2>&1; then
        timeout 0.8s git --no-optional-locks -C "$cwd" "$@" 2>/dev/null
    else
        git --no-optional-locks -C "$cwd" "$@" 2>/dev/null
    fi
}

if [[ -z "$git_branch" && -n "$cwd" && "$cwd" != "null" ]]; then
    if run_git rev-parse --is-inside-work-tree >/dev/null; then
        git_branch=$(run_git branch --show-current || true)
        if [[ -z "$git_branch" ]]; then
            git_branch=$(run_git rev-parse --short HEAD || true)
        fi
        if [[ -n "$(run_git status --porcelain -uno || true)" ]]; then
            git_dirty="true"
        else
            git_dirty="false"
        fi
    fi
fi

shorten_orch_model() {
    local m="$1"
    local nocase_set=0
    if shopt -q nocasematch; then
        nocase_set=1
    else
        shopt -s nocasematch
    fi
    if [[ "$m" =~ ^(Gemini\ 4|Gemini|Claude)[[:space:]]+(.+)$ ]]; then
        m="${BASH_REMATCH[2]}"
    fi
    if [[ "$m" =~ ^(.*)\(Medium\)(.*)$ ]]; then
        m="${BASH_REMATCH[1]}(Med)${BASH_REMATCH[2]}"
    fi
    if (( nocase_set == 0 )); then
        shopt -u nocasematch
    fi
    printf "%s" "$m"
}

read_orch_roles_from_settings() {
    local raw_lines=""
    if [[ -f "$AGY_SETTINGS_FILE" ]]; then
        raw_lines=$(jq -r '
            if (.orchestrator? | type) == "object" then
                (.orchestrator.planner // ""), (.orchestrator.executor // "")
            else empty end
        ' "$AGY_SETTINGS_FILE" 2>/dev/null || true)
    fi
    if [[ -n "$raw_lines" ]]; then
        local idx=0 line
        while IFS= read -r line; do
            if (( idx == 0 )) && [[ -z "$orch_planner" ]]; then
                orch_planner="$line"
            elif (( idx == 1 )) && [[ -z "$orch_executor" ]]; then
                orch_executor="$line"
            fi
            idx=$(( idx + 1 ))
        done <<< "$raw_lines"
    fi
}

quota_model="$model"
if [[ "$model" =~ ^[Oo]rchestrator ]]; then
    if [[ -z "$orch_planner" || -z "$orch_executor" ]]; then
        read_orch_roles_from_settings
    fi
    if [[ -n "$orch_planner" && -n "$orch_executor" ]]; then
        orch_arrow="→"
        if [[ "${AGY_CLASSIC_MODE:-0}" == "1" ]]; then
            orch_arrow="->"
        fi
        model="Orch: $(shorten_orch_model "$orch_planner") ${orch_arrow} $(shorten_orch_model "$orch_executor")"
        permission_mode_lc="${permission_mode,,}"
        if [[ "$permission_mode_lc" == "plan" ]]; then
            quota_model="$orch_planner"
        else
            quota_model="$orch_executor"
        fi
    fi
fi

bucket_5h=""
bucket_wk=""
if [[ "$quota_model" =~ [Aa][Rr][Gg][Oo][Nn] ]]; then
    bucket_5h="$argon_5h"
    bucket_wk="$argon_wk"
    if [[ -z "$bucket_5h" && -z "$bucket_wk" ]]; then
        bucket_5h="$gemini_5h"
        bucket_wk="$gemini_wk"
    elif [[ -z "$bucket_wk" ]]; then
        bucket_wk="$gemini_wk"
    fi
elif [[ "$quota_model" =~ ([Gg][Ee][Mm][Ii][Nn][Ii]|[Cc][Aa][Rr][Bb][Oo][Nn]|[Hh][Yy][Dd][Rr][Oo][Gg][Ee][Nn]|[Nn][Ee][Oo][Nn]) ]]; then
    bucket_5h="$gemini_5h"
    bucket_wk="$gemini_wk"
else
    bucket_5h="$thirdp_5h"
    bucket_wk="$thirdp_wk"
fi

IFS=$'\t' read -r quota_5h_key quota_5h_raw quota_5h_rem quota_5h_rst <<< "$bucket_5h"
IFS=$'\t' read -r quota_wk_key quota_wk_raw quota_wk_rem quota_wk_rst <<< "$bucket_wk"

if [[ -n "${AGY_STATUSLINE_NOW:-}" ]]; then
    now_ts="$AGY_STATUSLINE_NOW"
else
    printf -v now_ts '%(%s)T' -1 2>/dev/null || now_ts=""
    if [[ ! "$now_ts" =~ ^[0-9]+$ ]]; then
        now_ts="$(date +%s)"
    fi
fi
stale_threshold="${AGY_QUOTA_STALE_SECONDS:-120}"
quota_state_file="${AGY_QUOTA_STATE_FILE:-$AGY_CACHE_DIR/quota-state.json}"

is_active_turn=0
case "$agent_state" in
    thinking|working|running) is_active_turn=1 ;;
esac

# Load existing quota state once (single jq call) for both 5h and wk buckets
skey_5h=""
skey_wk=""
if [[ -n "$quota_5h_key" && -n "$quota_5h_raw" && -n "$quota_5h_rem" ]]; then
    skey_5h="${session_id}:${quota_5h_key}"
fi
if [[ -n "$quota_wk_key" && -n "$quota_wk_raw" && -n "$quota_wk_rem" ]]; then
    skey_wk="${session_id}:${quota_wk_key}"
fi

cur_state="{}"
declare -a qs_fields=()
if [[ ( -n "$skey_5h" || -n "$skey_wk" ) && "$now_ts" =~ ^[0-9]+$ && -s "$quota_state_file" ]]; then
    cur_state=$(<"$quota_state_file") 2>/dev/null || cur_state="{}"
    if [[ -n "$cur_state" ]]; then
        mapfile -t qs_fields < <(printf "%s" "$cur_state" | jq -r --arg k1 "$skey_5h" --arg k2 "$skey_wk" '
            def fields($k):
                if $k == "" or .[$k] == null then
                    "", "", "", "0", "", "", "0", "", ""
                else
                    .[$k] |
                    (.raw // ""),
                    (.rem // ""),
                    (.ts // ""),
                    (.tokens // 0),
                    (.prev_rem // ""),
                    (.prev_ts // ""),
                    (.prev_tokens // 0),
                    (.active_ts // ""),
                    (.prev_raw // "")
                end;
            fields($k1), fields($k2)
        ' 2>/dev/null || true)
    else
        cur_state="{}"
    fi
fi

# Compute staleness & burn-rate projection in pure bash; defer single atomic write
compute_quota_bucket() {
    local skey="$1" braw="$2" brem="$3" offset="$4" prefix="$5"
    if [[ -z "$skey" || ! "$now_ts" =~ ^[0-9]+$ ]]; then
        printf -v "${prefix}_age" "0"
        printf -v "${prefix}_eff" "%s" "$brem"
        printf -v "${prefix}_proj" "0"
        printf -v "${prefix}_write" "0"
        return 0
    fi

    local snap_raw="" snap_rem="" snap_ts="" snap_tok="0" prev_rem="" prev_ts="" prev_tok="0" active_ts="" prev_raw=""
    if (( ${#qs_fields[@]} >= offset + 9 )); then
        snap_raw="${qs_fields[$offset]}"
        snap_rem="${qs_fields[$((offset+1))]}"
        snap_ts="${qs_fields[$((offset+2))]}"
        snap_tok="${qs_fields[$((offset+3))]}"
        prev_rem="${qs_fields[$((offset+4))]}"
        prev_ts="${qs_fields[$((offset+5))]}"
        prev_tok="${qs_fields[$((offset+6))]}"
        active_ts="${qs_fields[$((offset+7))]}"
        prev_raw="${qs_fields[$((offset+8))]}"
    fi

    local need_write=0
    if [[ -z "$snap_raw" || "$snap_raw" != "$braw" || ! "$snap_ts" =~ ^[0-9]+$ ]]; then
        prev_raw="$snap_raw"
        prev_rem="$snap_rem"
        prev_ts="$snap_ts"
        prev_tok="${snap_tok:-0}"
        snap_raw="$braw"
        snap_rem="$brem"
        snap_ts="$now_ts"
        snap_tok="$curr_tokens"
        if (( is_active_turn == 1 )); then
            active_ts="$now_ts"
        else
            active_ts=""
        fi
        need_write=1
    elif (( is_active_turn == 1 )); then
        if [[ ! "$active_ts" =~ ^[0-9]+$ ]]; then
            active_ts="$now_ts"
            need_write=1
        fi
    elif [[ -n "$active_ts" ]]; then
        active_ts=""
        need_write=1
    fi

    local age=0
    if (( is_active_turn == 1 )) && [[ "$active_ts" =~ ^[0-9]+$ ]]; then
        age=$(( now_ts - active_ts ))
        if (( age < 0 )); then age=0; fi
    fi

    local eff_rem="$brem"
    local is_proj=0
    if (( is_active_turn == 1 && age >= stale_threshold )); then
        if [[ "$prev_rem" =~ ^[0-9]+$ && "$prev_ts" =~ ^[0-9]+$ ]] && (( prev_rem > brem && snap_ts > prev_ts )); then
            local delta_rem=$(( prev_rem - brem ))
            local delta_ts=$(( snap_ts - prev_ts ))
            local drop_time=$(( delta_rem * age / delta_ts ))
            local drop_tok=0
            if [[ "$prev_tok" =~ ^[0-9]+$ && "$snap_tok" =~ ^[0-9]+$ ]] && (( snap_tok > prev_tok && curr_tokens > snap_tok )); then
                drop_tok=$(( delta_rem * (curr_tokens - snap_tok) / (snap_tok - prev_tok) ))
            fi
            local drop="$drop_time"
            if (( drop_tok > drop )); then drop="$drop_tok"; fi
            if (( drop > 0 )); then
                eff_rem=$(( brem - drop ))
                if (( eff_rem < 0 )); then eff_rem=0; fi
                is_proj=1
            fi
        fi
    fi

    printf -v "${prefix}_age" "%d" "$age"
    printf -v "${prefix}_eff" "%s" "$eff_rem"
    printf -v "${prefix}_proj" "%d" "$is_proj"
    printf -v "${prefix}_write" "%d" "$need_write"
    printf -v "${prefix}_sraw" "%s" "$snap_raw"
    printf -v "${prefix}_srem" "%s" "${snap_rem:-0}"
    printf -v "${prefix}_sts" "%s" "${snap_ts:-0}"
    printf -v "${prefix}_stok" "%s" "${snap_tok:-0}"
    printf -v "${prefix}_praw" "%s" "$prev_raw"
    printf -v "${prefix}_prem" "%s" "$prev_rem"
    printf -v "${prefix}_pts" "%s" "$prev_ts"
    printf -v "${prefix}_ptok" "%s" "${prev_tok:-0}"
    printf -v "${prefix}_ats" "%s" "$active_ts"
}

q5_age=0 q5_eff="" q5_proj=0 q5_write=0 q5_sraw="" q5_srem=0 q5_sts=0 q5_stok=0 q5_praw="" q5_prem="" q5_pts="" q5_ptok=0 q5_ats=""
qwk_age=0 qwk_eff="" qwk_proj=0 qwk_write=0 qwk_sraw="" qwk_srem=0 qwk_sts=0 qwk_stok=0 qwk_praw="" qwk_prem="" qwk_pts="" qwk_ptok=0 qwk_ats=""

compute_quota_bucket "$skey_5h" "$quota_5h_raw" "$quota_5h_rem" 0 "q5"
compute_quota_bucket "$skey_wk" "$quota_wk_raw" "$quota_wk_rem" 9 "qwk"

quota_5h_age="$q5_age"
quota_5h_eff="$q5_eff"
quota_5h_proj="$q5_proj"
quota_wk_age="$qwk_age"
quota_wk_eff="$qwk_eff"
quota_wk_proj="$qwk_proj"

if (( q5_write == 1 || qwk_write == 1 )); then
    state_dir=$(dirname "$quota_state_file")
    if mkdir -p "$state_dir" 2>/dev/null; then
        new_state=$(printf "%s" "$cur_state" | jq -c \
            --argjson w1 "$q5_write" --arg k1 "$skey_5h" \
            --arg r1 "$q5_sraw" --argjson m1 "${q5_srem:-0}" --argjson t1 "${q5_sts:-0}" --argjson o1 "${q5_stok:-0}" \
            --arg pr1 "$q5_praw" --arg pm1 "$q5_prem" --arg pt1 "$q5_pts" --argjson po1 "${q5_ptok:-0}" --arg a1 "$q5_ats" \
            --argjson w2 "$qwk_write" --arg k2 "$skey_wk" \
            --arg r2 "$qwk_sraw" --argjson m2 "${qwk_srem:-0}" --argjson t2 "${qwk_sts:-0}" --argjson o2 "${qwk_stok:-0}" \
            --arg pr2 "$qwk_praw" --arg pm2 "$qwk_prem" --arg pt2 "$qwk_pts" --argjson po2 "${qwk_ptok:-0}" --arg a2 "$qwk_ats" '
            (if $w1 == 1 and $k1 != "" then
                . + {($k1): {
                    raw: $r1, rem: $m1, ts: $t1, tokens: $o1,
                    prev_raw: (if $pr1 == "" then null else $pr1 end),
                    prev_rem: (if $pm1 == "" then null else ($pm1 | tonumber) end),
                    prev_ts: (if $pt1 == "" then null else ($pt1 | tonumber) end),
                    prev_tokens: $po1,
                    active_ts: (if $a1 == "" then null else ($a1 | tonumber) end)
                }}
            else . end)
            | (if $w2 == 1 and $k2 != "" then
                . + {($k2): {
                    raw: $r2, rem: $m2, ts: $t2, tokens: $o2,
                    prev_raw: (if $pr2 == "" then null else $pr2 end),
                    prev_rem: (if $pm2 == "" then null else ($pm2 | tonumber) end),
                    prev_ts: (if $pt2 == "" then null else ($pt2 | tonumber) end),
                    prev_tokens: $po2,
                    active_ts: (if $a2 == "" then null else ($a2 | tonumber) end)
                }}
            else . end)
        ' 2>/dev/null || true)
        if [[ -n "$new_state" ]]; then
            tmp_state=$(mktemp "${state_dir}/.quota-state.XXXXXX" 2>/dev/null || true)
            if [[ -n "$tmp_state" ]]; then
                if printf "%s\n" "$new_state" > "$tmp_state" 2>/dev/null; then
                    mv -f "$tmp_state" "$quota_state_file" 2>/dev/null || rm -f "$tmp_state" 2>/dev/null || true
                else
                    rm -f "$tmp_state" 2>/dev/null || true
                fi
            else
                printf "%s\n" "$new_state" > "$quota_state_file" 2>/dev/null || true
            fi
        fi
    fi
fi

# --- 4. Theming & Colors ---
C_RESET="\e[0m"
C_BLINK="\e[5m"

# Pastel TrueColors
C_FG_READY="\e[38;2;183;204;133m"
C_FG_THINKING="\e[38;2;229;192;123m"
C_FG_WORKING="\e[38;2;97;175;239m"
C_FG_AGY="\e[38;2;198;120;221m"

# Status & Base
C_FG_DIM="\e[38;5;238m"
C_FG_GRAY="\e[38;5;245m"
C_FG_WARN="\e[38;5;214m"
C_FG_CRIT="\e[38;5;196m"

# Separator for simple whitespace design
DIV=" | "

# --- Helper to draw a small progress bar ---
draw_bar() {
    local pct="$1"
    local size="$2"
    local filled=$(( pct * size / 100 ))
    local bar=""
    for (( i=0; i<size; i++ )); do
        if (( i < filled )); then
            bar+="█"
        else
            bar+="░"
        fi
    done
    printf "%s" "$bar"
}

# --- Helper to format reset time ---
format_reset() {
    local sec="$1"
    if [[ -z "$sec" || ! "$sec" =~ ^[0-9]+$ || "$sec" -le 0 ]]; then
        return
    fi
    local d=$(( sec / 86400 ))
    local rem=$(( sec % 86400 ))
    local h=$(( rem / 3600 ))
    rem=$(( rem % 3600 ))
    local m=$(( rem / 60 ))
    if (( d > 0 )); then
        if (( h > 0 )); then
            printf "%dd %dh" "$d" "$h"
        else
            printf "%dd" "$d"
        fi
    elif (( h > 0 )); then
        if (( m > 0 )); then
            printf "%dh %dm" "$h" "$m"
        else
            printf "%dh" "$h"
        fi
    elif (( m > 0 )); then
        printf "%dm" "$m"
    else
        printf "<1m"
    fi
}

# --- Helper to format and truncate working directory ---
format_cwd() {
    local p="$1"
    local ellipsis="…"
    if [[ "${AGY_CLASSIC_MODE:-0}" == "1" ]]; then
        ellipsis="..."
    fi

    while [[ "$p" != "/" && "$p" == */ ]]; do
        p="${p%/}"
    done

    local home="${HOME:-}"
    while [[ -n "$home" && "$home" != "/" && "$home" == */ ]]; do
        home="${home%/}"
    done

    if [[ -n "$home" && "$home" != "/" ]]; then
        if [[ "$p" == "$home" ]]; then
            printf "%s" "~"
            return
        elif [[ "$p" == "$home/"* ]]; then
            p="~${p#"$home"}"
        fi
    fi

    if [[ "$p" == "/" || "$p" == "~" ]]; then
        printf "%s" "$p"
        return
    fi

    local prefix=""
    local rest="$p"
    if [[ "$p" == "~/"* ]]; then
        prefix="~/"
        rest="${p#\~/}"
    elif [[ "$p" == "/"* ]]; then
        prefix="/"
        rest="${p#/}"
    fi

    local -a raw_parts=()
    local -a parts=()
    IFS='/' read -ra raw_parts <<< "$rest"
    local seg
    for seg in "${raw_parts[@]}"; do
        if [[ -n "$seg" ]]; then
            parts+=("$seg")
        fi
    done

    local count="${#parts[@]}"
    if (( count == 0 )); then
        if [[ "$prefix" == "/" ]]; then
            printf "/"
        else
            printf "%s" "${prefix%/}"
        fi
    elif (( count == 1 )); then
        printf "%s%s" "$prefix" "${parts[0]}"
    elif (( count == 2 )); then
        printf "%s%s/%s" "$prefix" "${parts[0]}" "${parts[1]}"
    else
        printf "%s/%s/%s" "$ellipsis" "${parts[count-2]}" "${parts[count-1]}"
    fi
}

# --- 5. Icon Definitions (Universal Font-Safe & Classic Mode Support) ---
if [[ "${AGY_CLASSIC_MODE:-0}" == "1" ]]; then
    ICON_STATUS_IDLE="[IDLE]"
    ICON_STATUS_THINKING="[THINK]"
    ICON_STATUS_WORKING="[RUN]"
    ICON_STATUS_BLOCKED="[BLOCK]"
    ICON_MODEL="[MDL]"
    ICON_CWD="[DIR]"
    ICON_GIT_BRANCH="[GIT]"
    ICON_GIT_DIRTY="*"
    ICON_CTX="[CTX]"
    ICON_SUBAGENTS="[SUB]"
    ICON_TASKS="[TSK]"
    ICON_QUOTA_RESET=" "
    ICON_QUOTA_STALE="~"
else
    ICON_STATUS_IDLE="●"
    ICON_STATUS_THINKING="●"
    ICON_STATUS_WORKING="●"
    ICON_STATUS_BLOCKED="●"
    ICON_MODEL="◆"
    ICON_CWD="▪"
    ICON_GIT_BRANCH="git:"
    ICON_GIT_DIRTY="*"
    ICON_CTX="ctx"
    ICON_SUBAGENTS="sub:"
    ICON_TASKS="tsk:"
    ICON_QUOTA_RESET="·"
    ICON_QUOTA_STALE="~"
fi

# --- 6. Segment Assembly & Line Packing ---

declare -a SEG_CONTENT

# 1. Status Indicator (blinking dot while active, dimmed when idle)
status_icon=""
case "$agent_state" in
  idle|ready)
    status_icon="${C_FG_DIM}${ICON_STATUS_IDLE}${C_RESET}"
    ;;
  thinking)
    status_icon="${C_BLINK}${C_FG_THINKING}${ICON_STATUS_THINKING}${C_RESET}"
    ;;
  working|running)
    status_icon="${C_BLINK}${C_FG_READY}${ICON_STATUS_WORKING}${C_RESET}"
    ;;
  blocked)
    status_icon="${C_BLINK}${C_FG_CRIT}${ICON_STATUS_BLOCKED}${C_RESET}"
    ;;
  *)
    status_icon="${C_FG_DIM}${ICON_STATUS_IDLE}${C_RESET}"
    ;;
esac
SEG_CONTENT+=("$status_icon")

# 2. App Name
SEG_CONTENT+=("${C_FG_AGY}Agy CLI${C_RESET}")

# 3. Model
SEG_CONTENT+=("${C_FG_WORKING}${ICON_MODEL} ${model}${C_RESET}")

# 4. Working Directory
if [[ -n "$cwd" && "$cwd" != "null" ]]; then
    cwd_display="$(format_cwd "$cwd")"
    SEG_CONTENT+=("${C_FG_GRAY}${ICON_CWD} ${cwd_display}${C_RESET}")
fi

# 5. Git
if [[ -n "$git_branch" && "$git_branch" != "null" ]]; then
    if [[ "$git_dirty" == "true" ]]; then
        SEG_CONTENT+=("${C_FG_GRAY}${ICON_GIT_BRANCH} ${git_branch} ${C_FG_WARN}${ICON_GIT_DIRTY}${C_RESET}")
    else
        SEG_CONTENT+=("${C_FG_GRAY}${ICON_GIT_BRANCH} ${git_branch}${C_RESET}")
    fi
fi

# 6. Context
ctx_color="${C_FG_GRAY}"
if (( ctx_pct >= 90 )); then
    ctx_color="${C_FG_CRIT}"
elif (( ctx_pct >= 75 )); then
    ctx_color="${C_FG_WARN}"
fi
ctx_bar="$(draw_bar "$ctx_pct" 5)"
SEG_CONTENT+=("${C_FG_GRAY}${ICON_CTX}: ${ctx_color}${ctx_bar} ${ctx_pct}%${C_RESET}")

# 7. Workers (Subagents & Tasks)
if (( subagent_count > 0 || task_count > 0 )); then
    workers_content=""
    if (( subagent_count > 0 )); then
        workers_content+="${ICON_SUBAGENTS} ${subagent_count}"
    fi
    if (( task_count > 0 )); then
        if [[ -n "$workers_content" ]]; then workers_content+=" "; fi
        workers_content+="${ICON_TASKS} ${task_count}"
    fi
    SEG_CONTENT+=("${C_FG_THINKING}${workers_content}${C_RESET}")
fi

# 8. Quota 5H
if [[ -n "$quota_5h_rem" ]]; then
    q5h_val="${quota_5h_eff:-$quota_5h_rem}"
    q5h_prefix=""
    if (( quota_5h_proj == 1 )); then q5h_prefix="~"; fi
    q5h_color="${C_FG_READY}"
    if (( q5h_val <= 15 )); then q5h_color="${C_FG_CRIT}"
    elif (( q5h_val <= 40 )); then q5h_color="${C_FG_WARN}"
    fi
    q5_content="${C_FG_GRAY}5H: ${q5h_color}${q5h_prefix}${q5h_val}%${C_RESET}"
    if (( is_active_turn == 1 && quota_5h_age >= stale_threshold )); then
        stale_fmt=$(format_reset "$quota_5h_age")
        if [[ -n "$stale_fmt" ]]; then q5_content+="${C_FG_WARN} ${ICON_QUOTA_STALE}${stale_fmt}${C_RESET}"; fi
    fi
    rst_fmt=$(format_reset "$quota_5h_rst")
    if [[ -n "$rst_fmt" ]]; then q5_content+="${C_FG_GRAY} ${ICON_QUOTA_RESET} ${rst_fmt}${C_RESET}"; fi
    SEG_CONTENT+=("$q5_content")
elif [[ -n "$quota_wk_rem" ]]; then
    SEG_CONTENT+=("${C_FG_GRAY}5H: N/A${C_RESET}")
fi

# 9. Quota 7D
if [[ -n "$quota_wk_rem" ]]; then
    qwk_val="${quota_wk_eff:-$quota_wk_rem}"
    qwk_prefix=""
    if (( quota_wk_proj == 1 )); then qwk_prefix="~"; fi
    qwk_color="${C_FG_READY}"
    if (( qwk_val <= 15 )); then qwk_color="${C_FG_CRIT}"
    elif (( qwk_val <= 40 )); then qwk_color="${C_FG_WARN}"
    fi
    qwk_content="${C_FG_GRAY}7D: ${qwk_color}${qwk_prefix}${qwk_val}%${C_RESET}"
    if (( is_active_turn == 1 && quota_wk_age >= stale_threshold )); then
        stale_fmt=$(format_reset "$quota_wk_age")
        if [[ -n "$stale_fmt" ]]; then qwk_content+="${C_FG_WARN} ${ICON_QUOTA_STALE}${stale_fmt}${C_RESET}"; fi
    fi
    rst_fmt=$(format_reset "$quota_wk_rst")
    if [[ -n "$rst_fmt" ]]; then qwk_content+="${C_FG_GRAY} ${ICON_QUOTA_RESET} ${rst_fmt}${C_RESET}"; fi
    SEG_CONTENT+=("$qwk_content")
fi

# 9. Quota N/A fallback
if [[ -z "$quota_5h_rem" && -z "$quota_wk_rem" ]]; then
    SEG_CONTENT+=("${C_FG_GRAY}N/A${C_RESET}")
fi

# Dynamic Line Wrapping Logic

get_visible_length() {
    local extglob_set=0
    if shopt -q extglob; then
        extglob_set=1
    else
        shopt -s extglob
    fi
    # Strip ANSI escape sequences to compute length
    local s="${1//\\e\[*([0-9;])m/}"
    if (( extglob_set == 0 )); then
        shopt -u extglob
    fi
    REPLY="${#s}"
}

OUT=""
CURRENT_LEN=0

# Plain text divider length
get_visible_length "${C_FG_GRAY}${DIV}${C_RESET}"
DIV_LEN=$REPLY

for i in "${!SEG_CONTENT[@]}"; do
    content="${SEG_CONTENT[$i]}"
    
    get_visible_length "$content"
    seg_vis_len=$REPLY
    
    if (( CURRENT_LEN == 0 )); then
        # Start of line
        OUT+="${content}"
        CURRENT_LEN=$(( seg_vis_len ))
    else
        # If adding divider + content exceeds width, wrap to new line
        if (( CURRENT_LEN + DIV_LEN + seg_vis_len > term_width )); then
            OUT+="\n${content}"
            CURRENT_LEN=$(( seg_vis_len ))
        else
            OUT+="${C_FG_GRAY}${DIV}${C_RESET}${content}"
            CURRENT_LEN=$(( CURRENT_LEN + DIV_LEN + seg_vis_len ))
        fi
    fi
done

printf "%b\n" "$OUT"
