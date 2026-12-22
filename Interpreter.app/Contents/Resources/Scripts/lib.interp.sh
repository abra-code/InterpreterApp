# lib.interp.sh - shared library for the Interpreter applet. Sourced by every handler.
# POSIX /bin/sh (macOS bash 3.2). Validate with `sh -n`, never `bash -n`.

[ -n "${__INTERP_LIB:-}" ] && return 0
__INTERP_LIB=1

APPLET_NAME="Interpreter"
BUNDLE_ID="com.abracode.Interpreter"

# OMC runtime tools (resolved from the support dir OMC exports).
dialog="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
next_command="$OMC_OMC_SUPPORT_PATH/omc_next_command"
alert="$OMC_OMC_SUPPORT_PATH/alert"
pasteboard="$OMC_OMC_SUPPORT_PATH/pasteboard"
plutil="/usr/bin/plutil"

# Window + bundle paths.
window_uuid="${OMC_ACTIONUI_WINDOW_UUID:-}"
RESOURCES_DIR="$OMC_APP_BUNDLE_PATH/Contents/Resources"
SCRIPTS_DIR="$RESOURCES_DIR/Scripts"

# --- Substitutable outside world ---------------------------------------------
# Everything below names something this process cannot be allowed to reach in a
# test: an inference engine that loads gigabytes of weights, a Hugging Face
# download, the Finder, the user's real preferences and model library.
#
# omctest intercepts the OMC support tools by rebuilding $OMC_OMC_SUPPORT_PATH,
# which cannot reach an absolute path or a bundled binary, so a variable is the
# only seam available (omctest_guide.md section 8). One variable per binary,
# holding exactly one word.
#
# Nothing sets these in normal use - the defaults are the real thing, and the
# overrides exist for the test suite in ../Tests.
AGENT_BIN="${INTERP_AGENT_BIN:-$OMC_APP_BUNDLE_PATH/Contents/Support/MLX/mlx-agent}"
PDFUTIL_BIN="${INTERP_PDFUTIL_BIN:-$OMC_APP_BUNDLE_PATH/Contents/Support/pdfutil}"
# Source-language identification (Tools/langid in this repo, NaturalLanguage-based, milliseconds).
LANGID_BIN="${INTERP_LANGID_BIN:-$OMC_APP_BUNDLE_PATH/Contents/Support/langid}"
# llama.cpp engine for GGUF models (provisioned by update_interpreter.sh --with-llama; dylibs
# sit beside the binary). Absent in an MLX-only build - gguf models then fail to spawn cleanly.
LLAMA_SERVER_BIN="${INTERP_LLAMA_SERVER_BIN:-$OMC_APP_BUNDLE_PATH/Contents/Support/Llama.cpp/llama-server}"

defaults_tool="${INTERP_DEFAULTS_TOOL:-/usr/bin/defaults}"
open_tool="${INTERP_OPEN_TOOL:-/usr/bin/open}"
curl_tool="${INTERP_CURL_TOOL:-/usr/bin/curl}"
sysctl_tool="${INTERP_SYSCTL_TOOL:-/usr/sbin/sysctl}"

# The background workers, named through variables for the same reason. Each is
# an unbounded poll loop that owns a model broker or a multi-gigabyte download;
# left to run for real under test they would spawn engines, and - worse for the
# assertions - keep writing into the window while a section is reading it back.
# A test points these at recorders and asserts that the right worker was
# launched with the right arguments, which is all a handler is responsible for.
POLL_SCRIPT="${INTERP_POLL_SCRIPT:-$SCRIPTS_DIR/interp.poll.sh}"
MODELS_LOAD_SCRIPT="${INTERP_MODELS_LOAD_SCRIPT:-$SCRIPTS_DIR/interp.models.load.sh}"
MODELS_POLL_SCRIPT="${INTERP_MODELS_POLL_SCRIPT:-$SCRIPTS_DIR/interp.models.poll.sh}"
DOWNLOAD_WORKER_SCRIPT="${INTERP_DOWNLOAD_WORKER_SCRIPT:-$SCRIPTS_DIR/interp.download.worker.sh}"

# App support layout. Overridable for the same reason the tools are: this is the
# developer's real model library and session state, and a test that wrote into
# it would edit the machine it runs on.
APP_SUPPORT="${INTERP_APP_SUPPORT:-$HOME/Library/Application Support/Interpreter}"
MODELS_DIR="$APP_SUPPORT/Models"
SESSIONS_DIR="$APP_SUPPORT/Sessions"
CACHE_DIR="$APP_SUPPORT/Cache"
DOWNLOADS_DIR="$APP_SUPPORT/Downloads"

# The model chooser serves two KINDS of model library: translate (the paths above, the default)
# and transform (text transformers - Transformers/, its own cache, downloads and catalog). The
# chooser scripts are shared; interp_apply_kind rebinds the four library variables once, right
# after sourcing, and everything downstream follows. A chooser window's kind is recorded by WHERE
# its marker dir lives: a transform chooser's ".chooser.<uuid>" is under TRANSFORM_DOWNLOADS_DIR.
# That keeps deletion safe by construction - interp.models.delete stashes the pending model in the
# marker dir, so a confirm that resolved the other kind finds no pending file and removes nothing.
TRANSFORM_DOWNLOADS_DIR="$APP_SUPPORT/Downloads/Transformers"
INTERP_KIND=translate
interp_apply_kind() {   # $1 = translate | transform
    [ "$1" = transform ] || return 0
    INTERP_KIND=transform
    MODELS_DIR="$APP_SUPPORT/Transformers"
    CACHE_DIR="$APP_SUPPORT/Cache/Transformers"
    DOWNLOADS_DIR="$TRANSFORM_DOWNLOADS_DIR"
    INTERP_CATALOG_TSV="${INTERP_TRANSFORM_CATALOG_TSV:-$OMC_APP_BUNDLE_PATH/Contents/Resources/models.transform.catalog.tsv}"
}
# Apply the kind of the chooser window $1 (default: this handler's window).
interp_apply_window_kind() {   # [$1 = window uuid]
    local _uuid="${1:-$window_uuid}"
    [ -n "$_uuid" ] && [ -d "$TRANSFORM_DOWNLOADS_DIR/.chooser.$_uuid" ] && interp_apply_kind transform
    return 0
}

# ActionUI control ids (must match interpreter.window.json).
MODEL_PICKER=25
FROM_PICKER=20
TO_PICKER=21
SWAP_BTN=30
TRANSLATE_BTN=40
STOP_BTN=41
ESTIMATE_BTN=42
SRC_EDITOR=100
TGT_EDITOR=200
CHAR_TEXT=110
STATUS_TEXT=300

# Document-translation window control ids (must match doc.window.json). The pickers, Translate,
# Stop and status ids are deliberately shared with the text window so the mode-aware poller and
# the interp.from/to.changed + interp.stop handlers work in both windows without change.
QL_INPUT=120
QL_OUTPUT=220
INPUT_PATH_TEXT=130
OUTPUT_PATH_TEXT=230
CHOOSE_OUTPUT_BTN=231
REVEAL_OUTPUT_BTN=232

# mlx-agent map generation settings for translation.
EXTRA_EOS="<end_of_turn>"
GEN_TEMP="0"
GEN_MAXTOK="2048"
BUDGET_TOKENS="1200"

# --- helpers ---------------------------------------------------------------

pb_set() { "$pasteboard" "$1" set "$2"; }
pb_get() { "$pasteboard" "$1" get 2>/dev/null; }

# The two window-to-window handoff keys. They are GLOBAL - one document handoff
# and one selected-text handoff for the whole app - because each is consumed
# immediately by the window it opens.
#
# The prefix exists so a test run can have handoff keys of its own. Without it
# two omctest runs share one key in the login pasteboard server, and a value
# left behind by one run has been measured arriving in another; the same
# collision is possible, if far rarer, between two windows opened in quick
# succession in the running app. Empty in normal use, so the shipped key names
# are exactly what they were.
PB_PREFIX="${INTERP_PB_PREFIX:-}"
PB_DOC_INPUT="${PB_PREFIX}INTERP_DOC_INPUT_PATH"
PB_SERVICE_TEXT="${PB_PREFIX}INTERP_SERVICE_TEXT_FILE"
PB_SERVICE_TRANSFORM_TEXT="${PB_PREFIX}INTERP_SERVICE_TRANSFORM_TEXT_FILE"
PB_TDOC_INPUT="${PB_PREFIX}INTERP_TDOC_INPUT_PATH"

# Open the document-translation window for a file: stash the path on the private handoff key that
# interp.doc.init consumes, then chain to the doc window. Shared by the launch/drop dispatcher,
# File > Open, and the "Translate with Interpreter" file service so the handoff stays in one place.
route_document() { pb_set "$PB_DOC_INPUT" "$1"; "$next_command" "$OMC_CURRENT_COMMAND_GUID" "interp.doc"; }

# The same for the Text Transform document window (File > Open for Text Transform, and the
# "Rewrite with Interpreter" file service). Its own key, so a translation handoff and a transform
# handoff in flight together cannot open each other's window on the wrong file.
route_transform_document() { pb_set "$PB_TDOC_INPUT" "$1"; "$next_command" "$OMC_CURRENT_COMMAND_GUID" "interp.tdoc"; }

spool_dir_for() { echo "$SESSIONS_DIR/$1"; }

set_status()   { "$dialog" "$window_uuid" "$STATUS_TEXT" "$1"; }
enable_ctrl()  { "$dialog" "$window_uuid" "$1" omc_enable; }
disable_ctrl() { "$dialog" "$window_uuid" "$1" omc_disable; }

# Point a QuickLook view at a file, or clear it with "". The reload is FORCED: the element ignores
# a source string it already holds (ActionUI's preview keeps the last-applied path and compares
# against it), so a file overwritten in place - same path, new contents - would go on showing the
# previous translation. Clearing to "" first makes the second write a genuine change; the pause
# between the two is what keeps them two updates rather than one coalesced re-render.
#
# The pause is a margin, not a measurement: each write is handled synchronously on the main thread,
# so the two are separate renders as long as the run loop turns between them, which 0.3s buys
# comfortably unless the main thread is blocked for the whole interval (a modal alert, a very slow
# preview load). The failure mode if it is not enough is the old behavior - the pane keeps the
# previous contents - so this degrades to the bug rather than to something worse. The tempting
# deterministic alternative, alternating between "/path" and "file:///path" so the strings differ,
# is NOT usable: ActionUI resolves a "file://" source with URL(string:), which parses "#" and "?"
# as URL delimiters, so "notes#1.txt" - a legal APFS name - would preview "/dir/notes" instead.
# Showing the WRONG file is worse than failing to reload the right one. (Spaces and non-ASCII are
# fine there since macOS 14, which percent-encodes them; the delimiters are the real problem.)
set_quicklook() {   # $1 = view id, $2 = file path ("" clears the preview)
    "$dialog" "$window_uuid" "$1" ""
    [ -n "$2" ] || return 0
    /bin/sleep 0.3
    "$dialog" "$window_uuid" "$1" "$2"
}

# Present a modal alert over this window (ActionUI/OMC omc_present_alert): title, message, one OK
# button. Use this for errors the user must see now, rather than only leaving a status-line trace.
present_alert() { "$dialog" "$window_uuid" omc_window omc_present_alert "$1" "$2" "OK::"; }

# --- models shared with other apps --------------------------------------------
# A catalog model that another app has already downloaded is used where it is, never copied or
# linked: Hugging Face's own tools and Cadabra keep models in the Hugging Face cache, LM Studio in
# its models folder. Interpreter still gives such a model its own folder under Models/ (or
# Transformers/), because the folder's name is how the whole app knows a model's family and label;
# the folder holds only SHARED_MODEL_RECORD, which says where the model is:
#   model=<the .gguf file, or an MLX model folder>
#   drafter=<the model's DFlash drafter, when one was found beside it>     (optional)
#   source=Hugging Face | LM Studio
# and, if the user downloads the missing drafter, a drafter/ folder of Interpreter's own.
# interp_find_shared_models (lib.interp.models.sh) writes and removes these records; the helpers
# below read them, so a shared model works like a downloaded one everywhere else. A model
# Interpreter downloaded itself always wins over a shared copy. Interpreter never deletes a shared
# model: other apps use it.
HF_HUB_DIR="${INTERP_HF_HUB_DIR:-$HOME/.cache/huggingface/hub}"
LMSTUDIO_MODELS_DIR="${INTERP_LMSTUDIO_MODELS_DIR:-$HOME/.lmstudio/models}"
SHARED_MODEL_RECORD=shared-model.txt

# One value of a model dir's shared-model record (key model, drafter or source), or nothing.
shared_record_get() {   # $1 = model dir, $2 = key
    [ -f "$1/$SHARED_MODEL_RECORD" ] || return 0
    /usr/bin/sed -n "s/^$2=//p" "$1/$SHARED_MODEL_RECORD" | /usr/bin/head -n 1
}

# True when a directory holds a model Interpreter downloaded itself, of EITHER engine: an MLX
# safetensors dir (config.json) or a GGUF install (a single <file>.gguf inside).
model_own_install_at() {   # $1 = model dir
    [ -f "$1/config.json" ] && return 0
    set -- "$1"/*.gguf
    [ -f "$1" ]
}

# The shared model a model dir records - its .gguf file or MLX folder - when the dir holds no
# download of Interpreter's own and the recorded place still holds the model; else nothing.
shared_model_path() {   # $1 = model dir
    model_own_install_at "$1" && return 0
    local _p
    _p="$(shared_record_get "$1" model)"
    case "$_p" in
        /*.gguf) [ -f "$_p" ] && /usr/bin/printf '%s' "$_p" ;;
        /*)      [ -f "$_p/config.json" ] && /usr/bin/printf '%s' "$_p" ;;
    esac
    return 0
}

# True when a model dir stands for a shared model (see above), not a download of its own.
model_is_shared() {   # $1 = model dir
    local _p
    _p="$(shared_model_path "$1")"
    [ -n "$_p" ]
}

# True when a directory holds an installed model: a download of either engine, or a shared model.
# Every "is this installed" check routes through here, so the two engines and the two kinds of
# install stay indistinguishable to the rest of the app.
model_installed_at() {   # $1 = model dir
    model_own_install_at "$1" && return 0
    model_is_shared "$1"
}

# Engine of an installed model dir, by shape: mlx (config.json) or gguf (a .gguf file), for a
# shared model by the shape of the recorded place. Defaults to mlx so existing callers keep their
# exact behavior for anything unrecognized.
model_engine_of() {   # $1 = model dir
    if [ -f "$1/config.json" ]; then echo mlx; return 0; fi
    set -- "$1" "$1"/*.gguf
    if [ -f "$2" ]; then echo gguf; return 0; fi
    case "$(shared_model_path "$1")" in
        *.gguf) echo gguf ;;
        *)      echo mlx ;;
    esac
}

# The (first) .gguf file inside a gguf model dir, else a shared model's .gguf file; empty when none.
gguf_file_in() {   # $1 = model dir
    set -- "$1" "$1"/*.gguf
    if [ -f "$2" ]; then
        /usr/bin/printf '%s' "$2"
        return 0
    fi
    case "$(shared_model_path "$1")" in
        *.gguf) shared_model_path "$1" ;;
    esac
    return 0
}

# The folder an MLX engine loads: the model dir itself, or a shared model's folder.
model_weights_dir() {   # $1 = model dir
    local _p
    _p="$(shared_model_path "$1")"
    /usr/bin/printf '%s' "${_p:-$1}"
}

# A DFlash drafter: a small model made for one particular model, which guesses several tokens
# ahead from that model's own hidden states; the model checks the guesses in one pass, so it
# generates faster with the same text. A catalog row names its model's drafter (column 8), and
# the download worker puts it in the install's drafter/ folder: never beside the model, where
# gguf_file_in could take it for the model, and still inside the folder, so model_bytes (and with
# it the memory budget) counts it.
#
# The drafter's .gguf in a gguf model dir, else the one found beside a shared model, or nothing.
gguf_drafter_in() {   # $1 = model dir
    set -- "$1" "$1"/drafter/*.gguf
    if [ -f "$2" ]; then
        /usr/bin/printf '%s' "$2"
        return 0
    fi
    model_is_shared "$1" || return 0
    local _d
    _d="$(shared_record_get "$1" drafter)"
    case "$_d" in /*.gguf) [ -f "$_d" ] && /usr/bin/printf '%s' "$_d" ;; esac
    return 0
}

# How many tokens the drafter guesses at a time: 7 measured best for Muse Glimmer 1.5 30B with its
# DFlash-2 drafter on an M1 Pro with llama.cpp b13368 (2.3x on an edit, 1.7x on a summary, against
# 3 and 15, both slower; Private/spike/dflash-bench).
DRAFTER_DRAFT_MAX=7
# llama-server's own --fit-target default, in MiB: the room it leaves free on the GPU.
LLAMA_FIT_TARGET_DEFAULT_MIB=1024

# llama-server options that load the model dir's drafter, one per line (a path may hold spaces), or
# nothing: no drafter, or a load that already failed once in this spool (load.attempts), so the
# retry the poller makes is without it and a drafter llama-server refuses costs one attempt, not
# the model. --spec-type draft-dflash runs every DFlash family drafter (DFlash, DFlash-2, DSpark):
# llama.cpp picks the driver from the drafter's own header. llama-server fits the model to memory
# without the drafter and loads the drafter on top, so the room it leaves free grows by the
# drafter's size and 1 GiB for its context and buffers (Cadabra's rule).
drafter_launch_args() {   # $1 = spool dir, $2 = model dir
    [ -f "$1/load.attempts" ] && return 0
    local _drafter="$(gguf_drafter_in "$2")"
    [ -n "$_drafter" ] || return 0
    local _bytes="$(/usr/bin/stat -f %z -L "$_drafter" 2>/dev/null)"
    case "$_bytes" in ''|*[!0-9]*) _bytes=0 ;; esac
    /usr/bin/printf '%s\n' --spec-type draft-dflash --spec-draft-model "$_drafter" \
        --spec-draft-n-max "$DRAFTER_DRAFT_MAX" \
        --fit-target "$(( LLAMA_FIT_TARGET_DEFAULT_MIB + _bytes / 1048576 + 1024 ))"
}

# Resolve the model directory: the first translategemma-* dir under Models holding a model,
# else any dir holding one (either engine). Symlinks are resolved (the weight loader needs a
# real path). Prints the resolved path and returns 0, or returns 1 when no model is present.
resolve_model_dir() {
    local _d
    for _d in "$MODELS_DIR"/*translategemma*/ "$MODELS_DIR"/*/; do
        [ -d "$_d" ] || continue
        model_installed_at "${_d%/}" || continue
        ( cd "$_d" && pwd -P )
        return 0
    done
    return 1
}

model_label_for() { /usr/bin/basename "$1"; }

# The model FAMILY of an installed dir / repo name, matched case-insensitively on the name:
# translategemma | milmmt | hymt3 | hymt | generic (hymt is Hy-MT2, still recognized for
# installs made before Hy-MT3 replaced it in the catalog). The family decides how a translation
# job is composed (chat messages vs raw completion prompt) and how the broker is spawned.
model_family_of() {   # $1 = model dir path or repo name
    local _b=$(/usr/bin/basename "$1" | /usr/bin/tr '[:upper:]' '[:lower:]')
    case "$_b" in
        *translategemma*) echo translategemma ;;
        *milmmt*)         echo milmmt ;;
        *hy-mt3*|*hymt3*) echo hymt3 ;;
        *hy-mt*|*hymt*)   echo hymt ;;
        *)                echo generic ;;
    esac
}

# Every installed model directory (either engine - see model_installed_at), one resolved
# absolute path per line, in stable lexical order. translategemma-* first, then any other model
# dir (same order as resolve_model_dir), de-duplicated so a translategemma dir is not also
# listed by the catch-all.
list_model_dirs() {
    local _seen="" _d _r
    for _d in "$MODELS_DIR"/*translategemma*/ "$MODELS_DIR"/*/; do
        [ -d "$_d" ] || continue
        model_installed_at "${_d%/}" || continue
        _r=$( cd "$_d" && pwd -P )
        case "$_seen" in *"[$_r]"*) continue ;; esac
        _seen="$_seen[$_r]"
        /usr/bin/printf '%s\n' "$_r"
    done
}

# A short human label naming the model, e.g. "TranslateGemma 27B (4-bit)" or
# "MiLMMT-46 12B (4-bit)". Falls back to the bare directory name for anything that is not a
# recognised quant of a known family. Name parsing is case-insensitive (TranslateGemma repos
# use -12b-, MiLMMT repos -12B-).
model_display_label() {   # $1 = model dir path
    local _b="$(/usr/bin/basename "$1")" _p="" _q="" _f=""
    local _l=$(/usr/bin/printf '%s' "$_b" | /usr/bin/tr '[:upper:]' '[:lower:]')
    case "$_l" in *-30b-a3b-*) _p="30B-A3B" ;; *-27b-*) _p="27B" ;; *-12b-*) _p="12B" ;; *-4b-*) _p="4B" ;; *-7b-*) _p="7B" ;; *-1.8b-*) _p="1.8B" ;; esac
    case "$_l" in *8bit) _q="8-bit" ;; *6bit) _q="6-bit" ;; *5bit) _q="5-bit" ;; *4bit) _q="4-bit" ;; *2bit) _q="2-bit" ;; esac
    case "$(model_family_of "$_b")" in
        translategemma) _f="TranslateGemma" ;;
        milmmt)         _f="MiLMMT-46" ;;
        hymt3)          _f="Hy-MT3" ;;
        hymt)           _f="Hy-MT2" ;;
    esac
    if [ -n "$_f" ] && [ -n "$_p" ] && [ -n "$_q" ]; then /usr/bin/printf '%s %s (%s)' "$_f" "$_p" "$_q"; else /usr/bin/printf '%s' "$_b"; fi
}

# Spawn the long-lived map broker for a model into a spool, backgrounded with /dev/null stdin
# (it does NOT treat that as parent-death; it exits when the spool dir disappears or is reaped).
# Prints the broker's pid.
#
# ENGINE DISPATCH (by model-dir shape, see model_engine_of):
#   mlx  - mlx-agent map loads the safetensors dir in-process. TranslateGemma conversions need
#          "<end_of_turn>" unioned into the stop set (their generation_config omits it); MiLMMT
#          declares its stop tokens itself.
#   gguf - the applet launches the bundled llama-server on a free localhost port with the dir's
#          .gguf (spawn_llama_server below), then mlx-agent map --backend openai serves the SAME
#          spool from it. The broker owns the load wait: llama-server answers /health 503 while
#          loading and map's openai engine polls patiently, keeping status.json in "loading" -
#          so this function returns immediately either way and the poller's UI flow is identical
#          for both engines. The server's lifetime is tied to the broker's by a watchdog.
spawn_broker() {   # $1 = spool dir, $2 = model dir
    local _gguf _port _bpid
    if [ "$(model_engine_of "$2")" = gguf ]; then
        _gguf=$(gguf_file_in "$2")
        if [ -z "$_gguf" ] || [ ! -x "$LLAMA_SERVER_BIN" ]; then
            # No .gguf (half-installed) or no bundled llama.cpp: spawn nothing. The poller keeps
            # showing "loading" and retries next tick; the condition is diagnosable from this
            # marker (overwritten, not appended - the retry ticks must not grow a log).
            /usr/bin/printf 'gguf spawn failed: gguf=%s llama-server=%s\n' \
                "${_gguf:-none}" "$LLAMA_SERVER_BIN" > "$1/gguf.spawn.error"
            echo ""
            return 0
        fi
        # The model's drafter, when it has one (drafter_launch_args): one argument a line.
        local _spool="$1"
        local _drafter_args="$(drafter_launch_args "$1" "$2")"
        local _arg
        set --
        while IFS= read -r _arg; do
            [ -n "$_arg" ] && set -- "$@" "$_arg"
        done <<EOF
$_drafter_args
EOF
        _port=$(spawn_llama_server "$_spool" "$_gguf" "$@") || { echo ""; return 0; }
        "$AGENT_BIN" map --backend openai --base-url "http://127.0.0.1:$_port/v1" --spool "$_spool" \
            --temperature "$GEN_TEMP" --max-new-tokens "$GEN_MAXTOK" \
            < /dev/null >> "$_spool/agent.log" 2>&1 &
        _bpid=$!
        tie_llama_to_broker "$_spool" "$_bpid"
        echo "$_bpid"
        return 0
    fi
    if [ "$(model_family_of "$2")" = translategemma ]; then
        "$AGENT_BIN" map --model "$(model_weights_dir "$2")" --spool "$1" \
            --extra-eos-token "$EXTRA_EOS" --temperature "$GEN_TEMP" --max-new-tokens "$GEN_MAXTOK" \
            < /dev/null >> "$1/agent.log" 2>&1 &
    else
        "$AGENT_BIN" map --model "$(model_weights_dir "$2")" --spool "$1" \
            --temperature "$GEN_TEMP" --max-new-tokens "$GEN_MAXTOK" \
            < /dev/null >> "$1/agent.log" 2>&1 &
    fi
    echo $!
}

# Watchdog: when the broker dies - model switch, app quit, spool reaped - take the llama-server
# with it, whatever the death path was. Checks every 2s; the tiny subshell holds no window state.
# The server pid VALUE is captured NOW: the common broker-death cause is the spool being deleted
# on window close, so reading llama.pid after the death would find nothing and leak the server.
# The pid is re-verified by argv before the kill (kill_llama_pid) so a recycled pid is never
# signalled.
tie_llama_to_broker() {   # $1 = spool dir, $2 = broker pid
    local _bpid="$2"
    local _lpid="$(/bin/cat "$1/llama.pid" 2>/dev/null)"
    (
        while /bin/kill -0 "$_bpid" 2>/dev/null; do /bin/sleep 2; done
        kill_llama_pid "$_lpid"
    ) < /dev/null > /dev/null 2>&1 &
}

# Launch the bundled llama-server for a .gguf on a free localhost port. Prints the port (and
# records llama.pid/llama.port in the spool); returns 1 without printing when no port bound.
# Arguments after the gguf are extra server flags (a transformer preset's sampling defaults and
# context size), appended after the standard ones so they win.
# Any stale server recorded in this spool is retired FIRST and waited on, so a model switch
# never holds two ggufs in memory (mirrors ensure_broker's wait for the old MLX broker).
#
# Flags mirror AIChat V2's launch line: --jinja renders the gguf's own chat template
# server-side (the map broker never templates client-side); q8_0 KV cache halves context
# memory at negligible quality cost; --sleep-idle-seconds matches the MLX engine's idle-unload
# policy. Memory fitting is left to llama-server's own --fit default - Interpreter runs one
# model per window, not a fleet, so AIChat's sibling-aware budget is not needed.
spawn_llama_server() {   # $1 = spool dir, $2 = gguf file, [$3...] = extra flags ; prints the port
    local _spool="$1" _gguf="$2" _old _port _p _w _spid
    shift 2
    _old=$(/bin/cat "$_spool/llama.pid" 2>/dev/null)
    if [ -n "$_old" ]; then
        kill_llama_pid "$_old"
        _w=0
        while pid_alive "$_old" && [ "$_w" -lt 25 ]; do /bin/sleep 0.2; _w=$(( _w + 1 )); done
    fi
    /bin/rm -f "$_spool/llama.pid" "$_spool/llama.port"
    _port=""
    for _p in 8321 8322 8323 8324 8325 8326 8327 8328; do
        if ! /usr/bin/nc -z 127.0.0.1 "$_p" 2>/dev/null; then _port="$_p"; break; fi
    done
    [ -n "$_port" ] || return 1
    "$LLAMA_SERVER_BIN" --host 127.0.0.1 --port "$_port" --model "$_gguf" --jinja \
        --cache-type-k q8_0 --cache-type-v q8_0 --sleep-idle-seconds 600 "$@" \
        < /dev/null >> "$_spool/llama.log" 2>&1 &
    _spid=$!
    /usr/bin/printf '%s' "$_spid"  > "$_spool/llama.pid"
    /usr/bin/printf '%s' "$_port" > "$_spool/llama.port"
    echo "$_port"
}

# TERM a pid only after confirming argv[0] is our bundled llama-server (recycled-pid safety,
# the llama twin of kill_broker_pid).
kill_llama_pid() {   # $1 = pid
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    local _a="$(/bin/ps -p "$1" -o args= 2>/dev/null)"
    case "$_a" in
        "$LLAMA_SERVER_BIN"|"$LLAMA_SERVER_BIN "*) /bin/kill -TERM "$1" 2>/dev/null ;;
    esac
}

# TERM a pid only after confirming argv[0] is our bundled mlx-agent, so a recycled pid is safe.
kill_broker_pid() {   # $1 = pid
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    local _a="$(/bin/ps -p "$1" -o args= 2>/dev/null)"
    case "$_a" in
        "$AGENT_BIN"|"$AGENT_BIN "*) /bin/kill -TERM "$1" 2>/dev/null ;;
    esac
}

pid_alive() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; /bin/kill -0 "$1" 2>/dev/null; }

# A model that cannot load. mlx-agent map writes status.json {"state":"error","message":"Model
# load failed: <reason>"}, prints the same to agent.log and exits (status 0); a GGUF install with
# no .gguf spawns nothing at all (spawn_broker prints no pid). The poller took the dead broker for
# a crash, cleared its status and respawned it on the next tick, every second, so the window said
# "Loading model" forever. Now a broker that ended before it ever loaded (broker_never_loaded) is
# spawned LOAD_ATTEMPTS_MAX times in a row, then the poller gives up and shows the reason, until
# the selection or the model folder changes (spool/load.failed: "<broker key>|<folder
# signature>", then the reason).
LOAD_ATTEMPTS_MAX=2

# True when the spool's broker never got its model loaded: no status yet, still "loading", or the
# error mlx-agent reports for a failed load. Any other state means it loaded (a broker that dies
# after that is a crash, and is respawned).
broker_never_loaded() {   # $1 = spool
    [ -f "$1/status.json" ] || return 0
    local _state="$("$plutil" -extract state raw -o - "$1/status.json" 2>/dev/null)"
    case "$_state" in
        ''|loading) return 0 ;;
        error) ;;
        *) return 1 ;;
    esac
    local _msg="$("$plutil" -extract message raw -o - "$1/status.json" 2>/dev/null)"
    case "$_msg" in
        [Mm]odel\ load\ failed*) return 0 ;;
    esac
    return 1
}

# What identifies a model folder's contents: a download or reinstall makes a new folder (inode)
# or rewrites config.json, adding or removing a file changes the folder's time, and a shared
# model is identified by the file or folder it records.
model_dir_sig() {   # $1 = model dir
    /usr/bin/stat -f '%i %Fm' "$1" "$1/config.json" "$(shared_model_path "$1")" 2>/dev/null \
        | /usr/bin/tr '\n' ' '
}

# The reason the last broker gave for not loading: its status message, else what it appended to
# agent.log since it was spawned (spool/broker.logstart holds the log's size then), else a plain
# one. No final period: the status line adds its own sentence after it.
load_failure_reason() {   # $1 = spool, $2 = the broker's pid as recorded (empty: none was spawned)
    if [ -z "$2" ]; then
        printf '%s\n' "its files are incomplete"
        return 0
    fi
    local _reason="$("$plutil" -extract message raw -o - "$1/status.json" 2>/dev/null \
        | /usr/bin/sed -n 's/^[Mm]odel load failed: *//p')"
    if [ -z "$_reason" ]; then
        local _start="$(/bin/cat "$1/broker.logstart" 2>/dev/null)"
        case "$_start" in ''|*[!0-9]*) _start=0 ;; esac
        _reason="$(/usr/bin/tail -c "+$(( _start + 1 ))" "$1/agent.log" 2>/dev/null \
            | /usr/bin/sed -n 's/^.*[Mm]odel load failed: *//p' | /usr/bin/tail -1)"
    fi
    _reason="$(printf '%s' "$_reason" | /usr/bin/sed 's/[. ]*$//')"
    printf '%s\n' "${_reason:-it stopped while loading}"
}

# Records one broker that ended without ever loading its model (no status, still "loading", or
# mlx-agent's "Model load failed" error), for the model of broker key $2 in
# folder $3. Returns 0 when that was the last attempt (load.failed is written: do not respawn),
# 1 when the poller should try once more.
note_load_failure() {   # $1 = spool, $2 = broker key, $3 = model dir, $4 = the broker's recorded pid
    local _n="$(/bin/cat "$1/load.attempts" 2>/dev/null)"
    case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
    _n=$(( _n + 1 ))
    if [ "$_n" -lt "$LOAD_ATTEMPTS_MAX" ]; then
        /usr/bin/printf '%s' "$_n" > "$1/load.attempts"
        return 1
    fi
    {
        /usr/bin/printf '%s|%s\n' "$2" "$(model_dir_sig "$3")"
        load_failure_reason "$1" "$4"
    } > "$1/load.failed"
    /bin/rm -f "$1/load.attempts"
    return 0
}

# True while load.failed still holds for the model of broker key $2 in folder $3; otherwise it
# clears it, so the next spawn gets its full attempts.
load_failed_for() {   # $1 = spool, $2 = broker key, $3 = model dir
    [ -f "$1/load.failed" ] || return 1
    local _rec="$(/usr/bin/head -1 "$1/load.failed" 2>/dev/null)"
    local _sig="$(model_dir_sig "$3")"
    [ "$_rec" = "$2|$_sig" ] && return 0
    /bin/rm -f "$1/load.failed" "$1/load.attempts"
    return 1
}

# Free space (bytes) on the volume that would hold a path, as Finder counts it: including what
# macOS frees on demand (local Time Machine snapshots, caches), which it does as a download writes.
# df counts only blocks empty right now; on a Mac with many local snapshots it showed 38 GB where
# Finder showed 205 GB, and refused downloads that fit. The figure comes from
# volume_available_bytes.js (the reader Cadabra uses); df stays as the fallback for when it cannot
# be read. The path's nearest existing ancestor is probed, so a not-yet-created target still
# reports its destination volume.
VOLUME_READER_JS="${INTERP_VOLUME_READER_JS:-$SCRIPTS_DIR/volume_available_bytes.js}"
disk_free_bytes() {   # $1 = path
    local _p="$1"
    while [ -n "$_p" ] && [ ! -e "$_p" ]; do _p=$(/usr/bin/dirname "$_p"); [ "$_p" = "/" ] && break; done
    local _bytes
    _bytes="$(/usr/bin/osascript -l JavaScript "$VOLUME_READER_JS" "$_p" 2>/dev/null)"
    case "$_bytes" in
        ''|0|*[!0-9]*) /bin/df -k "$_p" 2>/dev/null | /usr/bin/awk 'NR==2 { print $4 * 1024; exit }' ;;
        *)             /usr/bin/printf '%s\n' "$_bytes" ;;
    esac
}

# --- shared translation helpers (used by both the text and document windows) -------------------

# 1-based row of a language code in the spool's langcodes file, or empty if absent.
lang_code_index() {   # $1 = spool, $2 = code
    /usr/bin/grep -n "^${2}\$" "$1/langcodes" 2>/dev/null | /usr/bin/head -1 | /usr/bin/cut -d: -f1
}

# Prompt name of a language code for a model FAMILY, from the family's language file
# (Resources/languages.<family>.tsv: code <TAB> prompt name; # comments allowed). That file is
# also the authority on which languages the family supports: no row (or no file) = no name.
# The prompt name can differ from the display name - e.g. MiLMMT-46 was trained on plain
# "Portuguese" and "Norwegian", not "Portuguese (Brazil)" or "Norwegian Bokmal". Quotes and
# backslashes are stripped so the name can be embedded in a JSON string (the shipped names
# contain neither; this is a guard, not a feature).
family_prompt_lang_name() {   # $1 = family, $2 = code
    [ -n "$1" ] && [ -n "$2" ] || return 0
    /usr/bin/awk -F'\t' -v c="$2" '/^[[:space:]]*#/ { next } $1==c { print $2; exit }' \
        "$RESOURCES_DIR/languages.$1.tsv" 2>/dev/null | /usr/bin/tr -d '"\\'
}

# Resolve a picker's 1-based index to a language code via the spool's langcodes file. Prints the
# code (empty for a missing/non-numeric index or an out-of-range row).
resolve_lang_code() {   # $1 = spool, $2 = 1-based index
    case "$2" in ''|*[!0-9]*) return 0 ;; esac
    /usr/bin/sed -n "${2}p" "$1/langcodes"
}

# --- Detect language: the From picker's first option ---------------------------------------
#
# The From picker offers "Detect language" above the languages, so its list is the To list with
# one row in front. Its codes live in their own file, fromcodes ("auto" then langcodes), and From
# indices resolve through it; a From index and a To index for the same language differ by one.
# "auto" is also what the FromLang preference holds while Detect is chosen.
#
# Detection itself is the bundled langid (NaturalLanguage, a few milliseconds). Below
# DETECT_MIN_CONFIDENCE it gives no answer rather than a guess - measured: ordinary phrases such
# as "Thank you", "Gracias" or "Wie geht's?" score 0.8-1.0, while a lone "Hello" scores 0.13 and
# "OK" comes back as Polish at 0.29.
DETECT_CODE="auto"
DETECT_LABEL="Detect language"
DETECT_MIN_CONFIDENCE="0.5"

resolve_from_code() {   # $1 = spool, $2 = 1-based From index
    case "$2" in ''|*[!0-9]*) return 0 ;; esac
    /usr/bin/sed -n "${2}p" "$1/fromcodes"
}

from_code_index() {   # $1 = spool, $2 = code
    /usr/bin/grep -n "^${2}\$" "$1/fromcodes" 2>/dev/null | /usr/bin/head -1 | /usr/bin/cut -d: -f1
}

# Display name of a language code, from languages.tsv ("Polish"); empty for an unknown code.
lang_display_name() {   # $1 = code
    [ -n "$1" ] || return 0
    /usr/bin/awk -F'\t' -v c="$1" '$2 == c { print $1; exit }' "$RESOURCES_DIR/languages.tsv" 2>/dev/null
}

# The language a plain-text file is written in, as one of the app's language codes.
# Prints the code and returns 0; otherwise prints a sentence for the status line and returns 1.
#
# langid answers with the language subtag ("pl"), plus the script where the recognizer reports one
# ("zh-Hant", with --keep-script; a langid older than 1.1 ignores the flag and says "zh"). The app
# lists some languages twice by variant - Portuguese (Brazil) and (Portugal), and Chinese without a
# script from an older langid - so an answer is matched exactly first, then by its language subtag.
# Among variants the first that is NOT the To language wins: Portuguese text with To set to
# Portuguese (Brazil) is then translated as Portuguese (Portugal) into Brazilian, which is the only
# reading of that request that does something, instead of being refused as "already Portuguese".
#
# The checks after the match are the reasons a detected language cannot be used: the app does not
# offer it, the selected model does not translate it (the family's filtered langcodes), or it is
# the To language already.
detect_source_language() {   # $1 = spool, $2 = To code, $3 = plain-text file
    local _spool="$1" _to="$2"
    # A build without the helper must not read as "this text is unclear".
    if [ ! -x "$LANGID_BIN" ]; then
        /usr/bin/printf '%s' "Language detection is missing from this copy of Interpreter. Choose the language under From."
        return 1
    fi
    local _raw
    _raw=$("$LANGID_BIN" --keep-script --min-confidence "$DETECT_MIN_CONFIDENCE" --file "$3" 2>/dev/null)
    _raw=$(/usr/bin/printf '%s' "$_raw" | /usr/bin/head -1 | /usr/bin/tr -cd 'A-Za-z-')
    if [ -z "$_raw" ]; then
        /usr/bin/printf '%s' "Could not tell which language this is. Choose it under From."
        return 1
    fi

    local _code=$(/usr/bin/grep -x -F -m 1 -e "$_raw" "$_spool/langcodes.all" 2>/dev/null)
    if [ -z "$_code" ]; then
        local _prim="${_raw%%-*}"
        # Variants the selected model translates come first (its filtered langcodes): langid says
        # plain "sr" for Serbian in either script, and Hy-MT3 offers only Serbian (Cyrillic) while
        # the app lists Serbian (Latin) first. The full list is the fallback, so an unsupported
        # language is still named in the refusal below.
        local _variants=$(/usr/bin/grep -e "^${_prim}\$" -e "^${_prim}-" "$_spool/langcodes" 2>/dev/null)
        [ -n "$_variants" ] || _variants=$(/usr/bin/grep -e "^${_prim}\$" -e "^${_prim}-" "$_spool/langcodes.all" 2>/dev/null)
        _code=$(/usr/bin/printf '%s\n' "$_variants" | /usr/bin/grep -v -x -F -e "$_to" | /usr/bin/head -1)
        [ -n "$_code" ] || _code=$(/usr/bin/printf '%s\n' "$_variants" | /usr/bin/head -1)
    fi
    if [ -z "$_code" ]; then
        /usr/bin/printf 'This text looks like a language Interpreter does not translate (%s). Choose it under From.' "$_raw"
        return 1
    fi

    local _name=$(lang_display_name "$_code")
    local _row=$(lang_code_index "$_spool" "$_code")
    if [ -z "$_row" ]; then
        /usr/bin/printf '%s' "This text is in $_name, which the selected model does not translate."
        return 1
    fi
    if [ "$_code" = "$_to" ]; then
        /usr/bin/printf '%s' "This text is already in $_name. Choose another To language."
        return 1
    fi
    /usr/bin/printf '%s' "$_code"
}

# Note the detected source language for the poller's status line ("Translating from Polish"), or
# clear the note for a job whose From language was chosen. Written before the job is published.
note_detected_language() {   # $1 = spool, $2 = detected code ("" = none)
    if [ -n "$2" ]; then
        /usr/bin/printf '%s' "$(lang_display_name "$2")" > "$1/from.detected"
    else
        /bin/rm -f "$1/from.detected"
    fi
}

# Populate the From/To language pickers for the CURRENT model family and restore the saved
# selection. The list is sorted alphabetically by display name (the shipped TSV stays the source
# of truth): we sort a copy into a temp file first (not a "sort | while" pipe) so the loop runs in
# this shell and $_opts survives it; sorting by the leading name field is safe because names
# contain no tabs. When the selected model's family ships a language file
# (languages.<family>.tsv), the options are FILTERED to the codes it lists, so the pickers only
# ever offer what the model supports; a family without one (generic) gets the full list. The
# family populated for is recorded in the spool (langfamily) so the poller can re-populate when a
# model switch changes it.
#
# A parallel ordered langcodes file lets handlers map a picker index -> language code. Selections
# persist as language CODES (FromLang/ToLang defaults keys) - an index would silently point at a
# different language whenever the family list changes. Legacy FromIndex/ToIndex values (1-based
# rows of the 49-language list builds before 1.0 sorted, see legacy_index_code) are migrated here,
# one-shot, by writing the resolved code. A saved code absent from the current family's list falls back - From
# to Detect language, To to es (then row 1) - WITHOUT persisting the fallback: the picker sets below
# are wrapped in a lang_quiet window that the change handlers honor, so switching to a family
# that lacks the saved language masks the preference for the session instead of erasing it -
# switching back restores it.
# The language code at a legacy FromIndex/ToIndex row. Those builds offered 49 languages, sorted by
# display name, and languages.translategemma.tsv lists exactly those 49: sorting its names the same
# way reproduces the old rows, which the grown languages.tsv no longer does (new names sort in
# among the old ones).
legacy_index_code() {   # $1 = 1-based row
    local _tab=$(/usr/bin/printf '\t')
    /usr/bin/awk -F'\t' '/^[[:space:]]*#/ { next } $1 != "" && $2 != "" { print $2 "\t" $1 }' \
        "$RESOURCES_DIR/languages.translategemma.tsv" 2>/dev/null | LC_ALL=C /usr/bin/sort -f \
        | /usr/bin/sed -n "${1}p" | /usr/bin/cut -f2 -d "$_tab"
}

populate_language_pickers() {   # $1 = spool
    local _spool="$1"
    local _tab=$(/usr/bin/printf '\t')
    local _sorted="$_spool/languages.sorted.tsv"
    local _family=$(model_family_of "$(/bin/cat "$_spool/model.dir" 2>/dev/null)")
    local _famfile="$RESOURCES_DIR/languages.$_family.tsv"
    local _opts="["
    local _first=1
    local _name _code _legacy
    LC_ALL=C /usr/bin/sort -f "$RESOURCES_DIR/languages.tsv" > "$_sorted"
    /bin/rm -f "$_spool/langcodes" "$_spool/langcodes.all"
    # 102 languages: nothing in the loop may start a process. The family's supported codes are read
    # once as "|en|es|...|" and matched with case (a code counts when its row has a name, the same
    # test family_prompt_lang_name makes), and the three code lists are collected in variables and
    # written once - three /usr/bin/printf appends per row took about 1.5 s.
    local _supported=""
    [ -f "$_famfile" ] && _supported="|$(/usr/bin/awk -F'\t' '/^[[:space:]]*#/ { next } $1 != "" && $2 != "" { printf "%s|", $1 }' "$_famfile" 2>/dev/null)"
    local _nl='
'
    local _all="" _codes=""
    while IFS="$_tab" read -r _name _code; do
        [ -n "$_name" ] || continue
        [ -n "$_code" ] || continue
        _all="$_all$_code$_nl"
        if [ -f "$_famfile" ]; then
            case "$_supported" in *"|$_code|"*) ;; *) continue ;; esac
        fi
        if [ "$_first" = 1 ]; then _first=0; else _opts="$_opts,"; fi
        _opts="$_opts\"$_name\""
        _codes="$_codes$_code$_nl"
    done < "$_sorted"
    /usr/bin/printf '%s' "$_all" > "$_spool/langcodes.all"
    /usr/bin/printf '%s' "$_codes" > "$_spool/langcodes"
    /usr/bin/printf '%s\n%s' "$DETECT_CODE" "$_codes" > "$_spool/fromcodes"
    _opts="$_opts]"
    /usr/bin/printf '%s' "$_family" > "$_spool/langfamily"

    local _from_opts="[\"$DETECT_LABEL\"]"
    [ "$_opts" = "[]" ] || _from_opts="[\"$DETECT_LABEL\",${_opts#[}"
    # The From list is the same with "Detect language" in front (see fromcodes above).
    "$dialog" "$window_uuid" "$FROM_PICKER" omc_set_property "options" "$_from_opts"
    "$dialog" "$window_uuid" "$TO_PICKER" omc_set_property "options" "$_opts"

    local _from_code=$("$defaults_tool" read "$BUNDLE_ID" FromLang 2>/dev/null)
    local _to_code=$("$defaults_tool" read "$BUNDLE_ID" ToLang 2>/dev/null)
    if [ -z "$_from_code" ]; then
        _legacy=$("$defaults_tool" read "$BUNDLE_ID" FromIndex 2>/dev/null)
        case "$_legacy" in ''|*[!0-9]*) ;; *) _from_code=$(legacy_index_code "$_legacy") ;; esac
        [ -n "$_from_code" ] && "$defaults_tool" write "$BUNDLE_ID" FromLang "$_from_code"
    fi
    if [ -z "$_to_code" ]; then
        _legacy=$("$defaults_tool" read "$BUNDLE_ID" ToIndex 2>/dev/null)
        case "$_legacy" in ''|*[!0-9]*) ;; *) _to_code=$(legacy_index_code "$_legacy") ;; esac
        [ -n "$_to_code" ] && "$defaults_tool" write "$BUNDLE_ID" ToLang "$_to_code"
    fi

    # No saved From (a first launch), or a saved language this family does not translate: Detect
    # language, row 1, which every family offers.
    local _from=$(from_code_index "$_spool" "$_from_code")
    case "$_from" in ''|*[!0-9]*) _from=1 ;; esac
    local _to=$(lang_code_index "$_spool" "$_to_code")
    [ -n "$_to" ] || _to=$(lang_code_index "$_spool" es)
    case "$_to" in ''|*[!0-9]*) _to=1 ;; esac

    # The To language as a CODE, for handlers that need it without a picker value in hand: the
    # document window names its output file after it, and the sets below are made inside the quiet
    # window, where interp.to.changed deliberately does nothing.
    #
    # It is a cache, not an authority. interp.to.changed is the only other writer, and it too skips
    # the quiet window, so a user pick made in those two seconds leaves this behind until the next
    # pick or the next Translate (which settles the destination from the picker itself). Anything
    # that would MISFILE a decision on a stale answer - the Save As memo - reads the picker instead.
    /usr/bin/printf '%s' "$(resolve_lang_code "$_spool" "$_to")" > "$_spool/to.code"

    # Quiet window for the programmatic sets below: the change handlers skip persisting inside
    # it, so a family-filter fallback (saved language not in this list) cannot overwrite the
    # saved preference. Mirrors the model picker's picker_quiet.
    /usr/bin/printf '%s' "$(( $(/bin/date +%s) + 2 ))" > "$_spool/lang_quiet"
    "$dialog" "$window_uuid" "$FROM_PICKER" "$_from"
    "$dialog" "$window_uuid" "$TO_PICKER" "$_to"
}

# Compose a translation job from source text (read on STDIN) and drop it into the spool for the
# map broker; the poller reflects progress/results. This is the shared core of dispatch used by
# both windows. The source text goes to a per-epoch file (printf %s never interprets content) so
# a rapid re-dispatch can never pair one job's text with another job's language metadata; job.json
# then carries only fixed, safe values. Callers hold the dispatch lock and own the UI transitions.
#
# The job's template is FAMILY-SPECIFIC (family of the spool's selected model.dir, written by
# the poller that owns the broker):
#   - translategemma (and generic): TranslateGemma's structured chat messages, rendered against
#     the model's own chat template ({type, source_lang_code, target_lang_code, text}). The
#     generic fallback also covers a missing model.dir (empty basename) - safe because Translate
#     is only reachable once the poller has a ready broker, which requires model.dir to exist;
#     a NEW raw-prompt family must be added to model_family_of and branched here explicitly, or
#     it would silently get this chat-messages job.
#   - milmmt: MiLMMT-46 ships NO chat template and is prompted as a raw completion per its model
#     card - "Translate this from <From> to <To>:\n<From>: ...\n<To>:" with add_special_tokens
#     false and ENGLISH LANGUAGE NAMES, not codes. The \n in the heredoc below are literal
#     two-character sequences, which is exactly what the JSON string needs.
#   - hymt3, hymt: Hy-MT3 and Hy-MT2 are chat-template families, but take a plain instruction
#     string (the official model-card English template, the same for both generations, target
#     language by ENGLISH NAME), not TranslateGemma's structured content. The template names
#     only the target; the source name is still resolved as the support check.
# Returns non-zero (publishing nothing) only when a named-language path (milmmt, hymt3, hymt) cannot
# resolve its language names - the caller surfaces that as a UI error.
publish_translation_job() {   # $1 = spool, $2 = from code, $3 = to code ; source text on STDIN
    local _spool="$1" _from="$2" _to="$3"
    local _family=$(model_family_of "$(/bin/cat "$_spool/model.dir" 2>/dev/null)")
    local _from_name="" _to_name=""
    case "$_family" in milmmt|hymt3|hymt)
        # Names come from the family's language file (its prompt names differ from the display
        # names - Portuguese/Norwegian for MiLMMT, plain "Chinese" for Hy-MT), which doubles as
        # the support check: an unsupported code resolves to nothing and the job is refused
        # rather than mistranslated.
        _from_name=$(family_prompt_lang_name "$_family" "$_from")
        _to_name=$(family_prompt_lang_name "$_family" "$_to")
        if [ -z "$_from_name" ] || [ -z "$_to_name" ]; then
            # Swallow stdin so the caller's pipe never blocks or SIGPIPEs, then report failure.
            /bin/cat > /dev/null
            return 1
        fi ;;
    esac

    local _epoch=$(pb_get "interp_epoch_${window_uuid}")
    case "$_epoch" in ''|*[!0-9]*) _epoch=0 ;; esac
    _epoch=$((_epoch + 1))
    pb_set "interp_epoch_${window_uuid}" "$_epoch"

    local _srcfile="source.${_epoch}.txt"
    /bin/cat > "$_spool/$_srcfile"

    if [ "$_family" = milmmt ]; then
        /bin/cat > "$_spool/job.json.tmp" <<EOF
{"epoch":$_epoch,"output":"stitch","budget_tokens":$BUDGET_TOKENS,"text_file":"$_srcfile","add_special_tokens":false,"prompt":"Translate this from $_from_name to $_to_name:\n$_from_name: {{chunk}}\n$_to_name:"}
EOF
    elif [ "$_family" = hymt3 ] || [ "$_family" = hymt ]; then
        /bin/cat > "$_spool/job.json.tmp" <<EOF
{"epoch":$_epoch,"output":"stitch","budget_tokens":$BUDGET_TOKENS,"text_file":"$_srcfile","messages":[{"role":"user","content":"Translate the following text into $_to_name. Note that you should only output the translated result without any additional explanation:\n\n{{chunk}}"}]}
EOF
    else
        /bin/cat > "$_spool/job.json.tmp" <<EOF
{"epoch":$_epoch,"output":"stitch","budget_tokens":$BUDGET_TOKENS,"text_file":"$_srcfile","messages":[{"role":"user","content":[{"type":"text","source_lang_code":"$_from","target_lang_code":"$_to","text":"{{chunk}}"}]}]}
EOF
    fi
    # Drop the previous job's output so the poller re-pushes only once the broker writes fresh
    # output. The timing stamp (translate.start) is NOT written here: the poller writes it when it
    # hands the job to the broker, so a wait in the queue or a model load is not counted as
    # translating, and a job withdrawn while it waited leaves the last run's timing alone.
    /bin/rm -f "$_spool/result.txt"
    queue_job_file "$_spool" "$_spool/job.json.tmp"
}

# Hand a built job to the poller (lib.interp.load.sh): job.next.json, not job.json - the poller
# moves it to job.json when the job's turn comes and the model is loaded. The model it was built
# for is recorded beside it: a job composed for one model family must not run on another.
queue_job_file() {   # $1 = spool, $2 = built job file
    /usr/bin/printf '%s' "$(/bin/cat "$1/model.dir" 2>/dev/null)" > "$1/job.next.model"
    # A job supersedes an Estimate Time request still waiting (lib.interp.load.sh): the job's turn
    # loads the same model, and its run is the better measurement.
    /bin/rm -f "$1/job.notice" "$1/estimate.next"
    /bin/mv "$2" "$1/job.next.json"
}

# True if the file carries the PDF signature "%PDF-" near its start. Detection is by content, not
# extension, so a PDF dropped or sent to the service without a .pdf suffix is still routed here. PDF
# readers - including the PDFKit helper this routes to - tolerate a few leading bytes before the
# header (a prepended BOM, stray whitespace, mail/gateway mangling), so we scan the first 1 KB rather
# than requiring the signature at offset 0: missing it would send a real PDF to textutil, which
# silently misreads the bytes as text and produces garbage. Scanning the same window PDFKit does
# keeps the two in agreement. A non-PDF that merely contains "%PDF-" early routes to the helper and
# fails cleanly ("can't read") instead of translating garbage, so the false-positive direction is safe.
is_pdf() {   # $1 = path
    /usr/bin/head -c 1024 "$1" 2>/dev/null | LC_ALL=C /usr/bin/grep -qa '%PDF-'
}

# Reject glyph-mapping garbage from a PDF whose fonts lack a usable ToUnicode map: such a PDF
# extracts as a single placeholder glyph repeated (PDFKit emits U+00FF, or the replacement char), so
# one character dominates the output, whereas real text - in any script - never concentrates on a
# single character. The analysis lives in pdf_text_usable.pl (a separate file, not composed inline
# here); it returns 0 for usable text and non-zero for garbage. Runs once per dispatch.
pdf_text_is_usable() {   # $1 = extracted text file
    /usr/bin/perl "$SCRIPTS_DIR/pdf_text_usable.pl" "$1" 2>/dev/null
}

# Convert a document to plain UTF-8 text, writing it to $2. Returns 0 on a real conversion, non-zero
# when the document could not be read.
#
# PDF is handled by the bundled pdfutil, NOT textutil: textutil cannot parse PDF and silently
# misreads the raw bytes as plain text, emitting binary garbage. With a spool ($3), PDFs go
# through pdf_extract_text - the page-by-page ladder with per-page Vision OCR fallback for
# scanned pages (cancellable, progress-reporting; see above), which needs the spool for its
# cancel/pid files and optionally the From language ($4) as the OCR hint. Without a spool
# (a context-free caller), PDFs get the plain `text` verb + garbage gate as before, no OCR.
# pdfutil output is already UTF-8.
#
# Everything else goes through textutil. Plain-text inputs are deliberately NOT short-circuited
# (copied) - they go through textutil too, because the translation pipeline needs UTF-8 and textutil
# normalizes to it: a UTF-16/BOM'd .txt (common from Windows) is correctly transcoded, whereas a raw
# copy would hand the model UTF-16 bytes. -encoding UTF-8 pins the OUTPUT encoding so the result is
# UTF-8 regardless of the OS/locale default. (textutil still can't reliably detect a BOM-less
# non-UTF-8 single-byte input and may mis-transcode it - but a copy would not fix that either.)
#
# textutil's OWN exit status is unusable: it returns 0 even for a file it cannot read - e.g. a
# .pages package yields "The file isn't in the correct format." on stderr and writes NO output while
# still exiting 0 - so we judge success by the real signals instead: a conversion FAILED if textutil
# emitted any diagnostic on stderr, or produced no output file. A stale $2 from a prior attempt is
# removed first so a missing file is detectable. A readable-but-empty document still succeeds here
# (an empty output file); the caller's whitespace check reports that separately as "nothing to
# translate".
convert_to_plain_text() {   # $1 = input path, $2 = output file, $3 = spool (optional), $4 = From lang (optional)
    /bin/rm -f "$2"

    if is_pdf "$1"; then
        local _rc
        if [ -n "$3" ]; then
            pdf_extract_text "$1" "$2" "$3" "$4"
            _rc=$?
            [ "$_rc" -ne 0 ] && /bin/rm -f "$2"
            return "$_rc"
        fi
        "$PDFUTIL_BIN" text "$1" > "$2" 2>/dev/null || { /bin/rm -f "$2"; return 1; }
        pdf_text_is_usable "$2" || { /bin/rm -f "$2"; return 1; }
        return 0
    fi

    local _err=$(/usr/bin/textutil -convert txt -encoding UTF-8 -output "$2" "$1" 2>&1 >/dev/null)
    [ -z "$_err" ] && [ -f "$2" ]
}

# --- PDF page-by-page extraction with OCR fallback ---------------------------------------------
#
# Extraction ladder for a PDF (used by convert_to_plain_text when given a spool):
#   1. ONE `pdfutil text --page-breaks` pass reads the whole text layer, form-feed separated.
#   2. Pages with no text (image-only scans; also EVERY page when the whole layer fails the
#      garbage gate, i.e. a junk text layer) are OCR'd INDIVIDUALLY via `pdfutil ocr -p k`
#      (Vision rasterizes and reads just that page). Per-page granularity is what makes the
#      slow path humane: the loop checks the spool's convert.cancel flag between pages (and
#      interp.stop also TERMs the currently recorded child, ocr.pid, argv-verified), so a
#      cancel loses at most one page of work; progress shows "page K of N".
#   3. Pages are stitched back in document order - text-layer pages verbatim, OCR pages from
#      Vision - so a mixed document (digital text with scanned inserts) loses nothing. That
#      case previously passed the whole-document gate and silently dropped the scanned pages.
#
# OCR is hinted with the user's From language (a translation app KNOWS the source language);
# if the hinted mode fails on a page (Vision has no recognizer for some tags), that page is
# retried with auto-detect and the remaining pages use auto-detect directly.
# Intra-page mixes (a text layer PLUS text trapped in images on the same page) stay the text
# layer's alone - region-aware merging is a future pdfutil feature, not shell-composable.

# OCR one page as a recorded, cancellable child. Honors the current $OCR_LANG_MODE (lang|auto)
# and downgrades it to auto if the hinted attempt fails but auto succeeds.
# Returns 0 = page text appended to $4, 1 = failed, 2 = cancelled.
pdf_ocr_page() {   # $1 = spool, $2 = input pdf, $3 = page number, $4 = append-to file, $5 = lang
    local _spool="$1" _pid _rc _try
    for _try in current auto; do
        if [ "$_try" = current ] && [ "$OCR_LANG_MODE" = lang ] && [ -n "$5" ]; then
            "$PDFUTIL_BIN" ocr --lang "$5" -p "$3" "$2" >> "$4" 2>/dev/null &
        elif [ "$_try" = auto ] && [ "$OCR_LANG_MODE" = lang ]; then
            OCR_LANG_MODE=auto
            "$PDFUTIL_BIN" ocr -p "$3" "$2" >> "$4" 2>/dev/null &
        elif [ "$_try" = current ] && [ "$OCR_LANG_MODE" = auto ]; then
            "$PDFUTIL_BIN" ocr -p "$3" "$2" >> "$4" 2>/dev/null &
        else
            break
        fi
        _pid=$!
        /usr/bin/printf '%s' "$_pid" > "$_spool/ocr.pid"
        wait "$_pid"
        _rc=$?
        /bin/rm -f "$_spool/ocr.pid"
        [ -f "$_spool/convert.cancel" ] && return 2
        [ "$_rc" -eq 0 ] && return 0
    done
    return 1
}

# The ladder described above. Returns 0 = text in $2, 1 = unreadable, 2 = cancelled.
pdf_extract_text() {   # $1 = input pdf, $2 = output txt, $3 = spool, $4 = From lang code (BCP-47)
    local _in="$1" _out="$2" _spool="$3" _lang="$4"
    local _raw="$_spool/pdf.pages.raw" _total _k _ptxt _need _done _rc
    # No language hint (the transform window has no From language): start in auto mode. In lang
    # mode with an empty hint, pdf_ocr_page would match none of its branches and fail every page.
    OCR_LANG_MODE=lang
    [ -n "$_lang" ] || OCR_LANG_MODE=auto

    # A wholly text-less PDF makes `text` itself exit non-zero ("no extractable text") - that
    # is the all-pages-scanned signal, not unreadability, so continue with an empty raw and
    # let every page classify as OCR-needed. TRUE unreadability (corrupt, locked) is judged by
    # `info`, which succeeds on any openable PDF regardless of its text layer.
    "$PDFUTIL_BIN" text --page-breaks "$_in" > "$_raw" 2>/dev/null || : > "$_raw"
    _total=$("$PDFUTIL_BIN" info "$_in" 2>/dev/null | /usr/bin/awk '/^pages:/ { print $2; exit }')
    case "$_total" in ''|*[!0-9]*|0) /bin/rm -f "$_raw"; return 1 ;; esac

    # Which pages carry text? A raw file the garbage gate rejects wholesale means the text
    # layer itself is junk - treat every page as OCR-needed rather than stitching garbage.
    local _empties=""
    if /usr/bin/tr '\f' '\n' < "$_raw" > "$_out.probe" && pdf_text_is_usable "$_out.probe"; then
        _k=1
        while [ "$_k" -le "$_total" ]; do
            _ptxt=$(/usr/bin/awk -v k="$_k" 'BEGIN{RS="\f"} NR==k' "$_raw")
            case "$_ptxt" in *[![:space:]]*) ;; *) _empties="$_empties $_k" ;; esac
            _k=$((_k + 1))
        done
    else
        _k=1; while [ "$_k" -le "$_total" ]; do _empties="$_empties $_k"; _k=$((_k + 1)); done
    fi
    /bin/rm -f "$_out.probe"

    # Fast path: every page has text - one tr, done.
    if [ -z "$_empties" ]; then
        /usr/bin/tr '\f' '\n' < "$_raw" > "$_out"
        /bin/rm -f "$_raw"
        return 0
    fi

    # Slow path: walk the pages in order, appending layer text or a per-page OCR result.
    _need=$(set -- $_empties; echo $#)
    _done=0
    : > "$_out.tmp"
    _k=1
    while [ "$_k" -le "$_total" ]; do
        if [ -f "$_spool/convert.cancel" ]; then
            /bin/rm -f "$_raw" "$_out.tmp"
            return 2
        fi
        case " $_empties " in
            *" $_k "*)
                _done=$((_done + 1))
                # Braced: bash 3.2 reads the first byte of a non-ASCII character as part of a bare
                # variable name, so "$_need" followed by the ellipsis expanded to nothing.
                set_status "Recognizing text — page $_done of ${_need}…"
                pdf_ocr_page "$_spool" "$_in" "$_k" "$_out.tmp" "$_lang"
                _rc=$?
                if [ "$_rc" -ne 0 ]; then
                    /bin/rm -f "$_raw" "$_out.tmp"
                    return "$_rc"
                fi
                /usr/bin/printf '\n' >> "$_out.tmp" ;;
            *)
                /usr/bin/awk -v k="$_k" 'BEGIN{RS="\f"} NR==k' "$_raw" >> "$_out.tmp"
                /usr/bin/printf '\n' >> "$_out.tmp" ;;
        esac
        _k=$((_k + 1))
    done
    /bin/rm -f "$_raw"
    /bin/mv "$_out.tmp" "$_out"
    return 0
}

# --- document-mode output file ------------------------------------------------------------------
# The translation is named after the language it is IN - "report.txt" -> "report-pl.txt" - so
# translating one document into several languages leaves a set of files that can be told apart
# rather than one "-translated.txt" that each run silently supersedes. The name therefore follows
# the To picker and is recomputed whenever it changes, not once when the window opens.

# The path a FRESH translation into <code> would take: "<name-no-ext>-<code>.txt" next to the
# original, made unique by appending -1, -2, ... so a file the user already has is never
# overwritten.
unique_output_path() {   # $1 = input path, $2 = target language code
    local _dir _base _cand _n
    _dir=$(/usr/bin/dirname "$1")
    _base=$(/usr/bin/basename "$1"); _base="${_base%.*}"
    _cand="$_dir/${_base}-${2}.txt"
    _n=1
    while [ -e "$_cand" ]; do
        _cand="$_dir/${_base}-${2}-${_n}.txt"
        _n=$((_n + 1))
    done
    /usr/bin/printf '%s' "$_cand"
}

# Remember the output path this window uses for a target language (spool/outputs/<code>).
doc_remember_output() {   # $1 = spool, $2 = target language code, $3 = path
    [ -n "$2" ] && [ -n "$3" ] || return 0
    /bin/mkdir -p "$1/outputs"
    /usr/bin/printf '%s' "$3" > "$1/outputs/$2"
}

# The output path this window uses for <code>, minting and remembering one on first use. The memo
# is what makes the name stable across a round trip through the To picker: the first translation
# into Polish creates "report-pl.txt", and coming back to Polish later reuses that file - a second
# Translate overwrites its OWN previous output - instead of uniquifying away from it to
# "report-pl-1.txt" because the file it is about to replace happens to exist. A path the user chose
# explicitly (Save As) is memoized the same way, so that choice survives switching language and
# back too. Prints nothing when there is no input document or no target language yet.
doc_output_path_for() {   # $1 = spool, $2 = target language code
    local _path _inp
    [ -n "$2" ] || return 0
    _path=$(/bin/cat "$1/outputs/$2" 2>/dev/null)
    if [ -z "$_path" ]; then
        _inp=$(/bin/cat "$1/input.path" 2>/dev/null)
        [ -n "$_inp" ] || return 0
        _path=$(unique_output_path "$_inp" "$2")
        doc_remember_output "$1" "$2" "$_path"
    fi
    /usr/bin/printf '%s' "$_path"
}

# Settle the document window's output on the file for <code>: record it and show it in the Output
# field, printing the path. Fails (and changes nothing) when there is no input document or no
# target language yet. Like every helper here, the spool argument says which window's STATE to
# read; the window WRITTEN to is always the ambient one ($window_uuid).
set_doc_output() {   # $1 = spool, $2 = target language code
    local _out
    _out=$(doc_output_path_for "$1" "$2")
    [ -n "$_out" ] || return 1
    /usr/bin/printf '%s' "$_out" > "$1/output.path"
    # Silenced: this function's stdout IS the path, and callers capture it (or redirect it into a
    # file), so anything the control tool has to say must not join it.
    "$dialog" "$window_uuid" "$OUTPUT_PATH_TEXT" "$_out" > /dev/null
    /usr/bin/printf '%s' "$_out"
}

# The same, with the right-hand preview and Reveal brought along: the file itself when it already
# exists (a language switched back to), and nothing otherwise, so the pane never goes on showing
# the PREVIOUS language's translation. This is the form for a change of destination the user did
# not ask to translate yet; a dispatch uses set_doc_output instead, keeping the outgoing
# translation on screen while the new one is being made.
refresh_doc_output() {   # $1 = spool, $2 = target language code
    local _out
    _out=$(set_doc_output "$1" "$2") || return 0
    if [ -f "$_out" ]; then
        set_quicklook "$QL_OUTPUT" "$_out"
        enable_ctrl "$REVEAL_OUTPUT_BTN"
    else
        set_quicklook "$QL_OUTPUT" ""
        disable_ctrl "$REVEAL_OUTPUT_BTN"
    fi
}

# Deliver a finished document translation: write the broker's result to the destination the job was
# dispatched with, then point the window's Output field, preview and Reveal at the file actually
# written - which is not necessarily the current default name, the To picker being free to move
# while a translation runs.
#
# Returns 0 when the file was written, 1 when the write failed (said so in the status line), and 2
# when there is no destination recorded at all, which is the caller's cue to try again later rather
# than treat this result as delivered.
deliver_doc_result() {   # $1 = spool
    local _out
    # The destination captured at dispatch, so a To change made while the job was in flight
    # (which re-derives the default name for the next run) cannot retarget this write.
    _out=$(/bin/cat "$1/job.output.path" 2>/dev/null)
    [ -n "$_out" ] || _out=$(/bin/cat "$1/output.path" 2>/dev/null)
    [ -n "$_out" ] || return 2

    # Atomic: the temporary lands beside the destination, so the move is a rename within one
    # filesystem and a reader never sees a half-written translation.
    if /bin/cat "$1/result.txt" > "$_out.part.$$" 2>/dev/null && /bin/mv "$_out.part.$$" "$_out" 2>/dev/null; then
        /usr/bin/printf '%s' "$_out" > "$1/output.path"
        "$dialog" "$window_uuid" "$OUTPUT_PATH_TEXT" "$_out"
        # Through set_quicklook because a re-translation into the SAME language overwrites the
        # same path, and an unforced QuickLook would keep showing the previous text.
        set_quicklook "$QL_OUTPUT" "$_out"
        enable_ctrl "$REVEAL_OUTPUT_BTN"
        return 0
    fi

    /bin/rm -f "$_out.part.$$"
    set_status "Could not write the translation to $_out"
    return 1
}

# A handler fired from a transform chooser window works on the transform library (see
# interp_apply_kind). Background scripts that receive their window uuid as an argument call
# interp_apply_window_kind themselves after setting it.
interp_apply_window_kind

# The model loading manager: one job at a time, and a memory budget for what is loaded.
source "$SCRIPTS_DIR/lib.interp.load.sh"
