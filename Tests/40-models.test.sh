#!/bin/sh
# Tests/40-models.test.sh - the model library and the model chooser.
#
# The chooser is the only place in the applet that deletes anything, and it
# deletes a directory holding several gigabytes that the user waited a long time
# to download. Its remove path is driven by a repo name read out of a FILE, and
# the guard in front of the rm -rf is the whole safety story - so that guard
# gets tested harder than anything else here.
#
# The card view ids are the other quiet hazard: they encode the row number
# arithmetically, and every per-card handler reverse-maps a trigger id back
# through that arithmetic. An off-by-one there acts on a different model than
# the one the user clicked.
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.interp.sh"

# A curated card list, the shape interp_curate_models emits: one line per card,
# eight tab-separated fields. The row NUMBER is what card view ids encode, which
# is why the lookup is by line and why blank lines would break it.
write_curated() { # <"section|family|author|repo|label|size|heavy|desc"> ...
    local spec
    /bin/mkdir -p "$(cache_dir)"
    : > "$(cache_dir)/curated.tsv"
    for spec; do
        printf '%s\n' "$spec" | /usr/bin/tr '|' '\t' >> "$(cache_dir)/curated.tsv"
    done
}

# The chooser window as it is after its cards have been built.
open_chooser() {
    reset_document
    machine_ram_gb 32
    omc_control_defaults models.window
    omc_run interp.models.init
}

section "an installed model is recognized by either engine's shape"
reset_document
mlx="$(make_mlx_model translategemma-12b-4bit)"
gguf="$(make_gguf_model hy-mt2-7b-q4)"
empty="$(make_empty_model_dir abandoned-download)"
check "an MLX safetensors dir counts"  "yes" "$(interp_is model_installed_at "$mlx")"
check "a GGUF dir counts"              "yes" "$(interp_is model_installed_at "$gguf")"
check "an empty directory does not"    "no"  "$(interp_is model_installed_at "$empty")"
check "the MLX engine is reported"     "mlx"  "$(interp_call model_engine_of "$mlx")"
check "and the GGUF one"               "gguf" "$(interp_call model_engine_of "$gguf")"
# The default is mlx so that anything unrecognized keeps the pre-GGUF behavior
# rather than being routed to a llama-server that cannot load it.
check "an unrecognized dir defaults to mlx" "mlx" "$(interp_call model_engine_of "$empty")"

section "the installed list skips what is not a model, and does not repeat itself"
listed="$(interp_call list_model_dirs)"
check "both models are listed" "2" "$(printf '%s\n' "$listed" | /usr/bin/grep -c '')"
check "the empty directory is not" "0" \
    "$(printf '%s\n' "$listed" | /usr/bin/grep -c 'abandoned-download')"
# The enumeration walks translategemma-* first and then everything, so without
# de-duplication a TranslateGemma directory would appear twice.
check "the translategemma dir appears once" "1" \
    "$(printf '%s\n' "$listed" | /usr/bin/grep -c 'translategemma-12b-4bit')"
check "and it comes first" "yes" \
    "$(contains "$(printf '%s\n' "$listed" | /usr/bin/sed -n 1p)" translategemma)"
check "resolve_model_dir agrees with the head of that list" \
    "$(printf '%s\n' "$listed" | /usr/bin/sed -n 1p)" "$(interp_call resolve_model_dir)"

section "families and labels are read off the directory name"
check "TranslateGemma"      "translategemma" "$(interp_call model_family_of translategemma-12b-4bit)"
check "MiLMMT-46"           "milmmt"         "$(interp_call model_family_of MiLMMT-46-12B-4bit)"
check "Hy-MT2, hyphenated"  "hymt"           "$(interp_call model_family_of Hy-MT2-7B-Q4)"
check "Hy-MT2, run together" "hymt"          "$(interp_call model_family_of hymt-7b)"
# Hy-MT3 is its own family (its own language list), and must not be swallowed by
# the Hy-MT2 pattern that also matches its name.
check "Hy-MT3, hyphenated"  "hymt3"          "$(interp_call model_family_of Hy-MT3-30B-A3B-4bit)"
check "Hy-MT3, run together" "hymt3"         "$(interp_call model_family_of hymt3-7b)"
check "a mixture-of-experts label names total and active params" "Hy-MT3 30B-A3B (4-bit)" \
    "$(interp_call model_display_label "$(models_dir)/Hy-MT3-30B-A3B-4bit")"
check "and a 2-bit build says so"           "Hy-MT3 30B-A3B (2-bit)" \
    "$(interp_call model_display_label "$(models_dir)/Hy-MT3-30B-A3B-2bit")"
check "a dense Hy-MT3 label"                "Hy-MT3 1.8B (8-bit)" \
    "$(interp_call model_display_label "$(models_dir)/Hy-MT3-1.8B-8bit")"
check "anything else"       "generic"        "$(interp_call model_family_of some-other-model)"
# Repo names differ in case between families (TranslateGemma uses -12b-, MiLMMT
# uses -12B-), so the parsing is case-insensitive on both sides.
check "a label is built from params and quant" "TranslateGemma 12B (4-bit)" \
    "$(interp_call model_display_label "$(models_dir)/translategemma-12b-4bit")"
check "case does not matter"                   "MiLMMT-46 12B (4-bit)" \
    "$(interp_call model_display_label "$(models_dir)/MiLMMT-46-12B-4bit")"
check "a name it cannot parse falls back to itself" "mystery-model" \
    "$(interp_call model_display_label "$(models_dir)/mystery-model")"

section "card view ids and row numbers are exact inverses"
check "row 0's base"  "2000" "$(interp_call interp_card_base_id 0)"
check "row 1's base"  "2010" "$(interp_call interp_card_base_id 1)"
check "row 7's base"  "2070" "$(interp_call interp_card_base_id 7)"
check "a base maps back"        "7" "$(interp_call interp_card_row_of_id 2070)"
# Every id in a card's block - title, badge, description, size, and the four
# buttons - has to map back to the SAME row, because a handler is given whichever
# one the user clicked.
check "so does the download button" "7" "$(interp_call interp_card_row_of_id 2075)"
check "and the info button"         "7" "$(interp_call interp_card_row_of_id 2076)"
check "and the delete button"       "7" "$(interp_call interp_card_row_of_id 2079)"
check "the next row starts a new block" "8" "$(interp_call interp_card_row_of_id 2080)"

section "a curated row is looked up by line, and a bad row number yields nothing"
write_curated \
  "best|translategemma|abracode|translategemma-27b-8bit|TranslateGemma 27B (8-bit)|18000000000|1|Best quality." \
  "recommended|milmmt|abracode|milmmt-46-12b-4bit|MiLMMT-46 12B (4-bit)|7000000000|0|Near-top quality."
check "row 1"        "best" "$(interp_call curated_row "$(cache_dir)/curated.tsv" 1 | /usr/bin/cut -f1)"
check "row 2"        "recommended" "$(interp_call curated_row "$(cache_dir)/curated.tsv" 2 | /usr/bin/cut -f1)"
check "row 0"        "" "$(interp_call curated_row "$(cache_dir)/curated.tsv" 0)"
check "a row past the end" "" "$(interp_call curated_row "$(cache_dir)/curated.tsv" 99)"
check "a non-numeric row"  "" "$(interp_call curated_row "$(cache_dir)/curated.tsv" abc)"

section "family display names and blurbs"
check "TranslateGemma" "TranslateGemma" "$(interp_call family_display_name translategemma)"
check "MiLMMT-46"      "MiLMMT-46"      "$(interp_call family_display_name milmmt)"
check "Hy-MT3"         "Hy-MT3"         "$(interp_call family_display_name hymt3)"
check "Hy-MT2"         "Hy-MT2"         "$(interp_call family_display_name hymt)"
check "an unknown family passes through" "whatever" "$(interp_call family_display_name whatever)"
check "every shipped family has a blurb" "yes" \
    "$([ -n "$(interp_call family_blurb translategemma)" ] &&
       [ -n "$(interp_call family_blurb milmmt)" ] &&
       [ -n "$(interp_call family_blurb hymt3)" ] &&
       [ -n "$(interp_call family_blurb hymt)" ] && echo yes || echo no)"
check "an unknown one has none" "" "$(interp_call family_blurb whatever)"
# Card fields are interpolated into JSON, so a quote or a backslash in one would
# produce an unparseable element rather than a wrong-looking card.
check "no blurb carries a character that would break the JSON" "0" \
    "$(for fam in translategemma milmmt hymt3 hymt; do interp_call family_blurb "$fam"; done \
        | /usr/bin/grep -c '["\\]')"

section "sizes are rendered, and an unknown size says so"
check "a real size"       "7.0 GB" "$(interp_call bytes_to_gb 7000000000)"
check "zero is unknown"   "?"      "$(interp_call bytes_to_gb 0)"
check "so is empty"       "?"      "$(interp_call bytes_to_gb '')"
check "and so is garbage" "?"      "$(interp_call bytes_to_gb 'not-a-number')"

section "the chooser opens with its sections hidden and a load in flight"
open_chooser
check_status "init ran" 0
check_exists "the chooser got a marker directory" "$(chooser_marker)"
check_exists "and a cache directory"              "$(cache_dir)"
# The sections are empty until the cards are built, and an empty titled box
# reads as "there is nothing in this category".
check "Best Quality is hidden"  "0" "$(ui_visible "$SECTION_BEST_ID")"
check "Recommended is hidden"   "0" "$(ui_visible "$SECTION_RECOMMENDED_ID")"
check "Faster is hidden"        "0" "$(ui_visible "$SECTION_FASTER_ID")"
check "the status line explains the wait" "Finding the best models for your Mac…" \
    "$(ui_value "$CHOOSER_STATUS_ID")"
# The catalog query is network work, so it is backgrounded and the window paints
# immediately. All this handler is responsible for is launching the two workers.
wait_for_calls interp.models.load.sh 1
wait_for_calls interp.models.poll.sh 1
check "the catalog loader was launched" "1" "$(fake_calls interp.models.load.sh)"
check "for this window"                 "$OMC_ACTIONUI_WINDOW_UUID" \
    "$(fake_arg_at interp.models.load.sh 1)"
check "and the download-state poller too" "1" "$(fake_calls interp.models.poll.sh)"
check "for this window"                   "$OMC_ACTIONUI_WINDOW_UUID" \
    "$(fake_arg_at interp.models.poll.sh 1)"
# It must not do the network work itself.
check "no catalog request was made from the handler" "0" "$(fake_calls curl)"

section "Refresh re-runs the load without touching anything else"
omc_run interp.models.refresh
wait_for_calls interp.models.load.sh 2
check "the loader ran again" "2" "$(fake_calls interp.models.load.sh)"
check "the status line says so" "Refreshing…" "$(ui_value "$CHOOSER_STATUS_ID")"
check "and the poller was not restarted" "1" "$(fake_calls interp.models.poll.sh)"

section "closing the chooser stops its poller and leaves downloads running"
omc_run interp.models.cancel
# The marker directory bounds the poller's lifetime: it loops on its existence.
check_absent "the marker directory is gone" "$(chooser_marker)"
# In-progress downloads are UI-decoupled on purpose, so reopening the chooser
# reconnects to them rather than restarting them.
check_exists "the downloads directory survives" "$(downloads_dir)"

# The chooser a window opens by itself when no model is installed (interp.models.offer) must not
# contact Hugging Face before the user asks: the catalog query is one request per catalog row.
section "a chooser the app opened by itself loads nothing until the user asks"
reset_document
machine_ram_gb 32
omc_control_defaults models.window
omc_run interp.models.offer.init
check_status "init ran" 0
check_exists "the chooser got its marker directory" "$(chooser_marker)"
check "Recommended is hidden" "0" "$(ui_visible "$SECTION_RECOMMENDED_ID")"
check "the status line says what the button does" \
    "No model is installed yet. Show Models asks Hugging Face which ones fit your Mac." \
    "$(ui_value "$CHOOSER_STATUS_ID")"
check "Refresh reads Show Models" "Show Models" "$(ui_prop "$CHOOSER_REFRESH_ID" title)"
# The download-state poller reads local state only, so it starts as for any chooser; waiting for
# it also gives a wrongly started loader the same time to show up.
wait_for_calls interp.models.poll.sh 1
check "the download-state poller started" "1" "$(fake_calls interp.models.poll.sh)"
check "no catalog load was started" "0" "$(fake_calls interp.models.load.sh)"
check "and no request was made" "0" "$(fake_calls curl)"

section "Show Models starts the load and turns back into Refresh"
omc_run interp.models.refresh
wait_for_calls interp.models.load.sh 1
check "the loader ran" "1" "$(fake_calls interp.models.load.sh)"
check "for this window" "$OMC_ACTIONUI_WINDOW_UUID" "$(fake_arg_at interp.models.load.sh 1)"
check "the status line explains the wait" "Finding the best models for your Mac…" \
    "$(ui_value "$CHOOSER_STATUS_ID")"
check "the button reads Refresh again" "Refresh" "$(ui_prop "$CHOOSER_REFRESH_ID" title)"
omc_run interp.models.refresh
wait_for_calls interp.models.load.sh 2
check "a second click is a plain Refresh" "Refreshing…" "$(ui_value "$CHOOSER_STATUS_ID")"
omc_run interp.models.cancel

# Cards an earlier check left in the cache come back without the network, so a download the user
# started, running or failed, still shows on its card in a chooser the app opened by itself.
section "a chooser the app opened by itself shows the cached cards, and still asks nothing"
reset_document
omc_control_defaults models.window
write_curated \
  "recommended|milmmt|abracode|milmmt-46-12b-4bit|MiLMMT-46 12B (4-bit)|1000|0|Near-top quality."
omc_run interp.models.offer.init
check_status "init ran" 0
wait_for_calls interp.models.load.sh 1
check "the loader was started" "1" "$(fake_calls interp.models.load.sh)"
check "to paint the cache only" "cached" "$(fake_arg_at interp.models.load.sh 2)"
check "and no request was made" "0" "$(fake_calls curl)"
check "Refresh still reads Show Models" "Show Models" "$(ui_prop "$CHOOSER_REFRESH_ID" title)"
omc_run interp.models.cancel
/bin/rm -f "$(cache_dir)/curated.tsv"

section "the Text Transform chooser the app opened by itself waits for the user too"
reset_document
omc_control_defaults models.window
omc_run interp.tmodels.offer.init
check_status "init ran" 0
check_exists "it is bound to the transform library" "$(transform_chooser_marker)"
check "Refresh reads Show Models" "Show Models" "$(ui_prop "$CHOOSER_REFRESH_ID" title)"
wait_for_calls interp.models.poll.sh 1
check "no catalog load was started" "0" "$(fake_calls interp.models.load.sh)"
omc_run interp.models.refresh
wait_for_calls interp.models.load.sh 1
check "Show Models starts it" "1" "$(fake_calls interp.models.load.sh)"
omc_run interp.models.cancel

section "Download spawns one worker, for the row that was clicked"
open_chooser
write_curated \
  "best|translategemma|abracode|translategemma-27b-8bit|TranslateGemma 27B (8-bit)|1000|1|Best quality." \
  "recommended|milmmt|abracode|milmmt-46-12b-4bit|MiLMMT-46 12B (4-bit)|1000|0|Near-top quality."
# Row 2's Download button. The id encodes the row, which is the only thing that
# tells the handler which model to fetch.
omc_trigger "$(( $(interp_call interp_card_base_id 2) + 5 ))"
omc_run interp.model.download
wait_for_calls interp.download.worker.sh 1
check "one worker was launched" "1" "$(fake_calls interp.download.worker.sh)"
check "for the second row's author" "abracode" "$(fake_arg_at interp.download.worker.sh 1)"
check "and its repo"                "milmmt-46-12b-4bit" \
    "$(fake_arg_at interp.download.worker.sh 2)"
check "the work directory was claimed" "preparing" \
    "$(/bin/cat "$(downloads_dir)/milmmt-46-12b-4bit/state" 2>/dev/null)"
check "and the worker's pid recorded" "yes" \
    "$([ -s "$(downloads_dir)/milmmt-46-12b-4bit/worker.pid" ] && echo yes || echo no)"
check "the button was disabled"      "0" \
    "$(ui_enabled "$(( $(interp_call interp_card_base_id 2) + 5 ))")"
check "the dispatch lock was released" "no" \
    "$([ -d "$(downloads_dir)/milmmt-46-12b-4bit/dispatch.lock" ] && echo yes || echo no)"

section "a second click while a worker is alive does not start another"
# The worker's pid is argv-verified, so a LIVE process whose argv looks like the
# worker is what "already downloading" means. This test owns the process.
spawn_fake_worker
live="$FAKE_WORKER_PID"
printf '%s' "$live" > "$(downloads_dir)/milmmt-46-12b-4bit/worker.pid"
check "the stand-in worker really is running" "yes" \
    "$(/bin/kill -0 "$live" 2>/dev/null && echo yes || echo no)"
printf 'downloading' > "$(downloads_dir)/milmmt-46-12b-4bit/state"
omc_trigger "$(( $(interp_call interp_card_base_id 2) + 5 ))"
omc_run interp.model.download
check "still just the one worker" "1" "$(fake_calls interp.download.worker.sh)"
/bin/kill -TERM "$live" 2>/dev/null
wait "$live" 2>/dev/null

section "an in-flight state whose worker died is respawned, not left stuck"
# An app quit mid-transfer leaves state=downloading with a dead pid. Treating
# that as an active download would strand the model forever; curl -C - resumes
# the partial bytes in staging.
printf '999999' > "$(downloads_dir)/milmmt-46-12b-4bit/worker.pid"
printf 'downloading' > "$(downloads_dir)/milmmt-46-12b-4bit/state"
omc_trigger "$(( $(interp_call interp_card_base_id 2) + 5 ))"
omc_run interp.model.download
wait_for_calls interp.download.worker.sh 2
check "a fresh worker was launched" "2" "$(fake_calls interp.download.worker.sh)"

section "an already-installed model is not downloaded again"
make_mlx_model milmmt-46-12b-4bit >/dev/null
/bin/rm -rf "$(downloads_dir)/milmmt-46-12b-4bit"
before="$(fake_calls interp.download.worker.sh)"
omc_trigger "$(( $(interp_call interp_card_base_id 2) + 5 ))"
omc_run interp.model.download
check "no worker was launched" "$before" "$(fake_calls interp.download.worker.sh)"
check "the card says Installed" "Installed" \
    "$(ui_value "$(( $(interp_call interp_card_base_id 2) + 2 ))")"
check "and its button is off"   "0" \
    "$(ui_enabled "$(( $(interp_call interp_card_base_id 2) + 5 ))")"

section "Download ignores a trigger that is not a card id"
open_chooser
write_curated \
  "best|translategemma|abracode|tg-a|TranslateGemma A|1000|1|Best." \
  "recommended|milmmt|abracode|mm-b|MiLMMT B|1000|0|Near-top."
# Stated honestly: the "-gt 2000" guard in the handler cannot be shown to
# change an outcome, and this section does not claim to test it. Every id it
# rejects is <= 2000, which reverse-maps to row 0 or a negative row, and
# curated_row rejects those too - so with the guard deleted the handler still
# launches nothing. What is pinned here is the OUTCOME for a trigger that is not
# a card, together with a positive control so it is not passing against a
# handler that never launches anything at all.
omc_trigger 910
omc_run interp.model.download
check "a chooser control's id starts nothing" "0" \
    "$(fake_calls interp.download.worker.sh)"
omc_trigger ""
omc_run interp.model.download
check "nor an empty trigger" "0" "$(fake_calls interp.download.worker.sh)"
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 5 ))"
omc_run interp.model.download
wait_for_calls interp.download.worker.sh 1
check "but a real card id does" "1" "$(fake_calls interp.download.worker.sh)"

section "Delete asks first, and deletes nothing by itself"
open_chooser
write_curated \
  "best|translategemma|abracode|translategemma-27b-8bit|TranslateGemma 27B (8-bit)|1000|1|Best." \
  "recommended|milmmt|abracode|milmmt-46-12b-4bit|MiLMMT-46 12B (4-bit)|1000|0|Near-top."
victim="$(make_mlx_model milmmt-46-12b-4bit)"
omc_trigger "$(( $(interp_call interp_card_base_id 2) + 9 ))"
omc_run interp.models.delete
wait_for_calls interp.models.load.sh 1
check_exists "the model is still installed" "$victim/config.json"
check "the user was asked, by name" "Delete MiLMMT-46 12B (4-bit)?" "$(ui_alert_title)"
check "the message says it can be downloaded again" "yes" \
    "$(contains "$(ui_alert_message)" 'download it again later')"
# Alert buttons carry no per-row context, which is why the pending model is
# stashed in the marker directory for the confirm handler to read.
check "the pending model was recorded" "milmmt-46-12b-4bit" \
    "$(/bin/cat "$(chooser_marker)/pending.delete" 2>/dev/null)"
check "the Delete button is wired to the confirm command" "interp.models.delete.confirm" \
    "$(ui_alert_action Delete)"

section "confirming removes the model and its download leftovers"
/bin/mkdir -p "$(downloads_dir)/milmmt-46-12b-4bit"
printf 'log\n' > "$(downloads_dir)/milmmt-46-12b-4bit.log"
omc_run interp.models.delete.confirm
check_absent "the model is gone"          "$victim"
check_absent "so is its download work dir" "$(downloads_dir)/milmmt-46-12b-4bit"
check_absent "and its log"                 "$(downloads_dir)/milmmt-46-12b-4bit.log"
check "the status line says what happened" "Deleted milmmt-46-12b-4bit." \
    "$(ui_value "$CHOOSER_STATUS_ID")"
# The cards are rebuilt so the row reverts to a Download button.
wait_for_calls interp.models.load.sh 2
check "the cards were rebuilt" "yes" \
    "$([ "$(fake_calls interp.models.load.sh)" -ge 2 ] && echo yes || echo no)"
# The pending file is consumed, so a stray second confirm cannot delete again.
check_absent "the pending record was consumed" "$(chooser_marker)/pending.delete"

section "a confirm with nothing pending deletes nothing"
keeper="$(make_mlx_model translategemma-27b-8bit)"
omc_run interp.models.delete.confirm
check_exists "the other model is untouched" "$keeper/config.json"

section "the delete guard refuses anything that is not a bare directory name"
# The pending file is read from disk, so a corrupted or crafted one must never
# reach the rm -rf as a path. The vectors are aimed at things a bypass would
# ACTUALLY destroy, which the obvious ones are not: "../../etc" and ".hidden"
# name paths that do not exist under Models, so rm is a silent no-op with or
# without the guard, and "." and ".." are refused by rm itself rather than by
# the applet. A section built on those passes with the guard deleted - measured.
#
# So: a canary one level up from Models, which "../canary" would reach, and a
# real nested directory, which "sub/dir" would reach.
canary="$(app_support)/canary"
/bin/mkdir -p "$canary" "$(models_dir)/sub/dir"
printf 'do not delete me' > "$canary/keep.txt"
for bad in "../canary" "sub/dir" ".." "."; do
    /bin/mkdir -p "$(chooser_marker)"
    printf '%s' "$bad" > "$(chooser_marker)/pending.delete"
    omc_run interp.models.delete.confirm
    check "refused: $bad - the canary survived" "do not delete me" \
        "$(/bin/cat "$canary/keep.txt" 2>/dev/null)"
    check "refused: $bad - the nested directory survived" "yes" \
        "$([ -d "$(models_dir)/sub/dir" ] && echo yes || echo no)"
    check "refused: $bad - the installed model survived" "yes" \
        "$([ -f "$keeper/config.json" ] && echo yes || echo no)"
done
# The positive control: the same handler DOES delete a legitimate bare name, so
# the refusals above are not passing against a handler that never deletes.
printf 'translategemma-27b-8bit' > "$(chooser_marker)/pending.delete"
omc_run interp.models.delete.confirm
check_absent "but a bare directory name goes through" "$keeper"
check "and the canary is still untouched" "do not delete me" \
    "$(/bin/cat "$canary/keep.txt" 2>/dev/null)"

section "Reveal opens the model directory, and only when it is there"
open_chooser
write_curated "best|translategemma|abracode|translategemma-27b-8bit|TranslateGemma|1000|1|Best."
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 8 ))"
omc_run interp.models.reveal
check "nothing was revealed for a model that is not installed" "0" "$(fake_calls open)"
installed="$(make_mlx_model translategemma-27b-8bit)"
# The trigger family is ONE-SHOT: omc_run clears it, exactly as the engine does
# after dispatching an event. A second dispatch needs its own.
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 8 ))"
omc_run interp.models.reveal
check "and the installed one was" "yes" "$(fake_arg open "$installed" 1)"
check "with -R" "yes" "$(fake_arg open -R 1)"

section "the Model picker resolves an index to a model directory"
reset_document
a="$(make_mlx_model translategemma-12b-4bit)"
b="$(make_gguf_model hy-mt2-7b-q4)"
/bin/mkdir -p "$(spool_dir)"
# modelpaths is the poller's index file: one resolved path per line, in picker
# order. The handler maps the picker's 1-based index through it.
printf '%s\n%s\n' "$a" "$b" > "$(spool_dir)/modelpaths"
omc_fire interp.model.changed "$MODEL_PICKER" 2
check "the second model was selected" "$b" "$(model_dir_of)"
# Persisted by NAME rather than path, so a moved Models directory cannot pin a
# dead path.
check "and remembered by directory name" "hy-mt2-7b-q4" "$(pref ModelName)"

section "the picker's last row is the Download sentinel, not a model"
omc_fire interp.model.changed "$MODEL_PICKER" 3
check "the chooser was opened" "1" "$(chain_asked interp.models)"
# The picker is snapped back to the current model, or it would sit there
# apparently stuck on "Download models…".
check "and the picker was put back on the current model" "2" "$(ui_value "$MODEL_PICKER")"
check "the selection itself did not change" "$b" "$(model_dir_of)"

section "the picker ignores what it should ignore"
chains_reset
omc_fire interp.model.changed "$MODEL_PICKER" "not-a-number"
check "a non-numeric index" "$b" "$(model_dir_of)"
check "and it opened nothing" "0" "$(chain_asked interp.models)"
# Re-selecting what is already selected is what the poller's own refreshes look
# like, and rewriting model.dir would make the poller restart the broker.
before_mtime="$(/usr/bin/stat -f %m "$(spool_dir)/model.dir")"
omc_fire interp.model.changed "$MODEL_PICKER" 2
check "re-selecting the same model changes nothing" "$before_mtime" \
    "$(/usr/bin/stat -f %m "$(spool_dir)/model.dir")"

section "a picker fire inside the poller's quiet window is not a user choice"
pref_set ModelName "hy-mt2-7b-q4"
printf '%s' "$(( $(/bin/date +%s) + 5 ))" > "$(spool_dir)/picker_quiet"
omc_fire interp.model.changed "$MODEL_PICKER" 1
# The poller's own option and value updates fire this handler. Honoring them
# would let an auto-selection overwrite the model the user chose.
check "the selection is unchanged"  "$b" "$(model_dir_of)"
check "and so is the preference"    "hy-mt2-7b-q4" "$(pref ModelName)"

section "the RAM-aware curation, which decides what a Mac is offered"
# The most intricate logic in the applet, and the only section that gives the
# sysctl fake a positive control: without one, "no catalog request was made"
# elsewhere reads 0 because nothing in the suite can make it non-zero, and a
# seam that had been dropped would still look green while the suite quietly
# started talking to Hugging Face.
#
# The cache file is the shape interp_fetch_catalog produces:
#   family  author  repo  params  bits  size_bytes
reset_document
cache="$(cache_dir)/curated-input.tsv"
/bin/mkdir -p "$(cache_dir)"
{
    printf 'translategemma\tabracode\ttranslategemma-27b-8bit\t27\t8\t28000000000\n'
    printf 'translategemma\tabracode\ttranslategemma-27b-4bit\t27\t4\t15000000000\n'
    printf 'translategemma\tabracode\ttranslategemma-12b-4bit\t12\t4\t7000000000\n'
    printf 'translategemma\tabracode\ttranslategemma-4b-8bit\t4\t8\t4500000000\n'
} > "$cache"

machine_ram_gb 64
curated="$(interp_call interp_curate_models "$cache")"
check "sysctl really was consulted" "1" "$(fake_calls sysctl)"
check "a 64 GB Mac is offered the largest variant first" "best" \
    "$(printf '%s\n' "$curated" | /usr/bin/sed -n 1p | /usr/bin/cut -f1)"
check "and that is the 8-bit 27B" "translategemma-27b-8bit" \
    "$(printf '%s\n' "$curated" | /usr/bin/sed -n 1p | /usr/bin/cut -f4)"
check "the card label is built from params and quant" "TranslateGemma 27B (8-bit)" \
    "$(printf '%s\n' "$curated" | /usr/bin/sed -n 1p | /usr/bin/cut -f5)"
check "every row carries the family blurb" "0" \
    "$(printf '%s\n' "$curated" | /usr/bin/awk -F'\t' '$8 == "" { n++ } END { print n+0 }')"

# The same catalog on a small Mac must not offer what will not load: peak is
# weights*1.15 + 1.5 GB and the offer ceiling is 92% of RAM, so a 28 GB model
# needs far more than 16 GB.
machine_ram_gb 16
small="$(interp_call interp_curate_models "$cache")"
check "a 16 GB Mac is not offered the 27B 8-bit" "0" \
    "$(printf '%s\n' "$small" | /usr/bin/grep -c 'translategemma-27b-8bit')"
check "nor the 27B 4-bit"                        "0" \
    "$(printf '%s\n' "$small" | /usr/bin/grep -c 'translategemma-27b-4bit')"
check "but it is offered something"              "yes" \
    "$([ -n "$small" ] && echo yes || echo no)"
# The positive control for the two zeros above: the same variants ARE offered
# when the machine can hold them.
check "while the 64 GB Mac was offered the 27B" "1" \
    "$(printf '%s\n' "$curated" | /usr/bin/grep -c 'translategemma-27b-8bit')"

machine_ram_gb 4
# Nothing in this catalog fits 4 GB, and what the curation does then is emit no
# rows. It still exits 0 - the exit status comes from the pipeline's tail, not
# from the awk that decided there was nothing to offer - so the assertion is on
# the OUTPUT, which is what the chooser actually consumes.
check "a machine too small for anything is offered no cards" "" \
    "$(interp_call interp_curate_models "$cache")"
check "and an empty catalog is refused outright" "no" \
    "$(interp_is interp_curate_models "$(cache_dir)/nonexistent.tsv")"

section "translation: one best and one fast pick across families, then the rest"
# The translation chooser reads the catalog in GLOBAL quality order and picks
# across families, so the exact card list per Mac size is the whole contract.
# Sizes are the real download sizes, rounded; the thresholds are peak =
# weights*1.15 + 1.5 GB against 75% of RAM (runs well) and 92% (offered, Heavy).
xcache="$(cache_dir)/curated-across.tsv"
write_xcache() {
    /bin/mkdir -p "$(cache_dir)"
    {
        printf 'hymt3\ttencent\tHy-MT3-30B-A3B-4bit\t30A3\t4\t19500000000\n'
        printf 'hymt3\ttencent\tHy-MT3-30B-A3B-2bit\t30A3\t2\t13100000000\n'
        printf 'hymt3\ttencent\tHy-MT3-7B-8bit\t7\t8\t8700000000\n'
        printf 'hymt3\ttencent\tHy-MT3-7B-4bit\t7\t4\t5100000000\n'
        printf 'translategemma\tabracode\ttranslategemma-27b-it-6bit\t27\t6\t22000000000\n'
        printf 'translategemma\tabracode\ttranslategemma-27b-it-4bit\t27\t4\t15200000000\n'
        printf 'translategemma\tabracode\ttranslategemma-12b-it-6bit\t12\t6\t9600000000\n'
        printf 'hymt3\ttencent\tHy-MT3-1.8B-8bit\t1.8\t8\t1900000000\n'
        printf 'translategemma\tabracode\ttranslategemma-4b-it-8bit\t4\t8\t4200000000\n'
    } > "$xcache"
}
write_xcache
# One "section repo heavy" item per card, joined with ";".
cards_at() { # <GB>
    machine_ram_gb "$1"
    interp_call interp_curate_models "$xcache" \
        | /usr/bin/awk -F'\t' '{ printf "%s%s %s %s", (NR > 1 ? ";" : ""), $1, $4, $7 }'
}
# An 8 GB Mac: only the 1.8B runs well, so it is the best pick and there is no
# separate fast one; the 7B 4-bit is still offered, marked Heavy.
check "8 GB" \
    "best Hy-MT3-1.8B-8bit 0;other Hy-MT3-7B-4bit 1;other translategemma-4b-it-8bit 0" \
    "$(cards_at 8)"
# 16 GB: the 7B 8-bit is best; its 4-bit sibling is not offered again as an
# other card, because each family and size appears once.
check "16 GB" \
    "best Hy-MT3-7B-8bit 0;fast Hy-MT3-1.8B-8bit 0;other translategemma-12b-it-6bit 0;other translategemma-4b-it-8bit 0" \
    "$(cards_at 16)"
# 24 GB: the 30B fits only at 2 bits, which still beats the 7B.
check "24 GB" \
    "best Hy-MT3-30B-A3B-2bit 0;fast Hy-MT3-1.8B-8bit 0;other Hy-MT3-7B-8bit 0;other translategemma-27b-it-4bit 0;other translategemma-12b-it-6bit 0;other translategemma-4b-it-8bit 0" \
    "$(cards_at 24)"
# 32 GB: the 30B 4-bit. TranslateGemma 27B would be Heavy at 6 bits, so its
# card is the 4-bit build that runs well.
check "32 GB" \
    "best Hy-MT3-30B-A3B-4bit 0;fast Hy-MT3-1.8B-8bit 0;other Hy-MT3-7B-8bit 0;other translategemma-27b-it-4bit 0;other translategemma-12b-it-6bit 0;other translategemma-4b-it-8bit 0" \
    "$(cards_at 32)"
machine_ram_gb 32
check "a mixture-of-experts card names total and active parameters" "Hy-MT3 30B-A3B (4-bit)" \
    "$(interp_call interp_curate_models "$xcache" | /usr/bin/sed -n 1p | /usr/bin/cut -f5)"
# Text Transform keeps its per-family sections; only translation changed.
check "Text Transform still curates into its own three sections" "" \
    "$(interp_eval "INTERP_KIND=transform; interp_curate_models '$xcache'" \
        | /usr/bin/cut -f1 | /usr/bin/grep -v -x -E 'best|recommended|faster')"
check "and does produce cards from the same catalog" "yes" \
    "$([ -n "$(interp_eval "INTERP_KIND=transform; interp_curate_models '$xcache'")" ] && echo yes || echo no)"

section "the shipped translation catalog is well formed"
# The curation trusts the catalog's columns and order, so a malformed row would
# silently drop or mislabel a model rather than fail.
catalog="$APP_RESOURCES/models.catalog.tsv"
check "every row has 5 columns, or 7 for a GGUF model" "" \
    "$(/usr/bin/awk -F'\t' '!/^#/ && NF && NF != 5 && !(NF == 7 && $6 == "gguf") { print NR": "$0 }' "$catalog")"
check "params are billions, or <total>A<active> for a mixture of experts" "" \
    "$(/usr/bin/awk -F'\t' '!/^#/ && NF && $4 !~ /^[0-9]+(\.[0-9]+)?(A[0-9]+(\.[0-9]+)?)?$/ { print NR": "$4 }' "$catalog")"
check "every family has a display name and a blurb" "" \
    "$(for fam in $(/usr/bin/awk -F'\t' '!/^#/ && NF { print $1 }' "$catalog" | /usr/bin/sort -u); do
         [ "$(interp_call family_display_name "$fam")" != "$fam" ] && [ -n "$(interp_call family_blurb "$fam")" ] || echo "$fam"
       done)"
check "Hy-MT2 is no longer offered" "0" \
    "$(/usr/bin/awk -F'\t' '!/^#/ && $1 == "hymt"' "$catalog" | /usr/bin/grep -c .)"
check "Hy-MT3 is" "yes" \
    "$([ "$(/usr/bin/awk -F'\t' '!/^#/ && $1 == "hymt3"' "$catalog" | /usr/bin/grep -c .)" -gt 0 ] && echo yes || echo no)"
check "and every catalog family is one model_family_of recognizes" "" \
    "$(/usr/bin/awk -F'\t' '!/^#/ && NF { print $1 "\t" $3 }' "$catalog" | while IFS="$(printf '\t')" read -r fam repo; do
         [ "$(interp_call model_family_of "$repo")" = "$fam" ] || echo "$repo"
       done)"

section "the real loader paints a cached curation only when it matches the catalog"
# Everywhere else the loader is a fake; here it runs for real, in cached mode,
# which touches no network. It must put the translation sections into their
# boxes (best 1100, fast 1200, other 1300), and it must not paint a cache an
# older app version left behind: that may name a retired model.
reset_document
omc_control_defaults models.window
machine_ram_gb 32
write_curated \
  "best|hymt3|tencent|Hy-MT3-30B-A3B-4bit|Hy-MT3 30B-A3B (4-bit)|1000|0|Most accurate." \
  "fast|hymt3|tencent|Hy-MT3-1.8B-8bit|Hy-MT3 1.8B (8-bit)|1000|0|Fast." \
  "other|translategemma|abracode|translategemma-12b-it-6bit|TranslateGemma 12B (6-bit)|1000|0|Other."
/bin/rm -f "$(cache_dir)/curated.stamp"
# The app starts the loader with /bin/sh (the script is not executable).
/bin/sh "$APP_SCRIPTS/interp.models.load.sh" "$OMC_ACTIONUI_WINDOW_UUID" cached >"$OMCTEST_WORK/loader.log" 2>&1
loader_rc=$?
check "the loader ran cleanly" "0 " "$loader_rc $(/bin/cat "$OMCTEST_WORK/loader.log")"
check "a cache with no catalog stamp is not painted" "0" \
    "$(ui_writes 1102 | /usr/bin/grep -c .)"
check "and no card was recorded" "no" \
    "$([ -s "$(chooser_marker)/cards" ] && echo yes || echo no)"
interp_call interp_cache_stamp > "$(cache_dir)/curated.stamp"
/bin/sh "$APP_SCRIPTS/interp.models.load.sh" "$OMC_ACTIONUI_WINDOW_UUID" cached >"$OMCTEST_WORK/loader.log" 2>&1
loader_rc=$?
check "and ran cleanly again" "0 " "$loader_rc $(/bin/cat "$OMCTEST_WORK/loader.log")"
check "a cache stamped with this catalog is painted" "3" \
    "$(/usr/bin/grep -c '' "$(chooser_marker)/cards" 2>/dev/null)"
check "the best card went into the first box" "1" "$(ui_writes 1102 | /usr/bin/grep -c .)"
check "the fast card into the second"         "1" "$(ui_writes 1202 | /usr/bin/grep -c .)"
check "the other card into the third"         "1" "$(ui_writes 1302 | /usr/bin/grep -c .)"
check "and all three boxes were shown" "yes" \
    "$([ "$(ui_writes 1100 | /usr/bin/grep -c omc_show)" -ge 1 ] &&
       [ "$(ui_writes 1200 | /usr/bin/grep -c omc_show)" -ge 1 ] &&
       [ "$(ui_writes 1300 | /usr/bin/grep -c omc_show)" -ge 1 ] && echo yes || echo no)"
check "cached mode asked nothing of the network" "0" "$(fake_calls curl)"
omc_run interp.models.cancel
/bin/rm -f "$(cache_dir)/curated.tsv" "$(cache_dir)/curated.stamp"

section "an installed model of a retired family keeps a card, its info sheet and Delete"
# Hy-MT2 shipped in 1.0 and is no longer in the catalog. Without a card, a user
# who installed it could neither read its info nor delete it from the app.
reset_document
machine_ram_gb 32
write_xcache
make_gguf_model Hy-MT2-7B-8bit >/dev/null
retired="$(interp_call interp_curate_models "$xcache" | /usr/bin/grep 'Hy-MT2')"
check "it gets exactly one card" "1" "$(printf '%s\n' "$retired" | /usr/bin/grep -c .)"
check "in Other Models, labeled like any other, never Heavy" "other|hymt|tencent|Hy-MT2-7B-8bit|Hy-MT2 7B (8-bit)|0" \
    "$(printf '%s\n' "$retired" | /usr/bin/awk -F'\t' '{ print $1 "|" $2 "|" $3 "|" $4 "|" $5 "|" $7 }')"
# The fake weights file is "GGUF\n": the size is what is on disk, not a download.
check "sized from the disk" "5" "$(printf '%s\n' "$retired" | /usr/bin/cut -f6)"
check "and placed after the catalog's cards" "Hy-MT2-7B-8bit" \
    "$(interp_call interp_curate_models "$xcache" | /usr/bin/tail -1 | /usr/bin/cut -f4)"
check "a retired model that is not installed is never offered" "0" \
    "$(interp_call interp_curate_models "$xcache" | /usr/bin/grep -c 'Hy-MT2-7B-4bit')"
check "nor in the Text Transform chooser" "0" \
    "$(interp_eval "INTERP_KIND=transform; interp_curate_models '$xcache'" | /usr/bin/grep -c 'Hy-MT2')"
/bin/rm -rf "$(models_dir)/Hy-MT2-7B-8bit"
check "and the card goes when the model does" "0" \
    "$(interp_call interp_curate_models "$xcache" | /usr/bin/grep -c 'Hy-MT2')"
# Its info sheet links the real GGUF repository, from models.retired.tsv.
open_chooser
write_curated "other|hymt|tencent|Hy-MT2-7B-8bit|Hy-MT2 7B (8-bit)|5|0|Retired."
omc_trigger 2013
omc_run interp.models.info
info_md="$(ui_value 4010)"
check "the info sheet credits Tencent's Hy-MT2" "yes" "$(contains "$info_md" "Created by Tencent (Hy-MT2).")"
check "and links the real repository" "yes" "$(contains "$info_md" "huggingface.co/tencent/Hy-MT2-7B-GGUF")"
omc_run interp.models.cancel
/bin/rm -f "$(cache_dir)/curated.tsv"
# A cached curation can still hold the card of a retired model deleted since
# (in Finder, or while offline): painting it would offer a retired model for
# download. Its row still counts, so the next card keeps its id.
reset_document
omc_control_defaults models.window
write_curated \
  "other|hymt|tencent|Hy-MT2-7B-8bit|Hy-MT2 7B (8-bit)|5|0|Retired." \
  "other|translategemma|abracode|translategemma-12b-it-6bit|TranslateGemma 12B (6-bit)|1000|0|Other."
interp_call interp_cache_stamp > "$(cache_dir)/curated.stamp"
/bin/sh "$APP_SCRIPTS/interp.models.load.sh" "$OMC_ACTIONUI_WINDOW_UUID" cached >"$OMCTEST_WORK/loader.log" 2>&1
check "a deleted retired model's cached card is not painted" "2020" \
    "$(/bin/cat "$(chooser_marker)/cards" 2>/dev/null | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
omc_run interp.models.cancel
/bin/rm -f "$(cache_dir)/curated.tsv" "$(cache_dir)/curated.stamp"

section "the cache stamp follows the catalog and the curation rules"
check "it is not empty" "yes" "$([ -n "$(interp_call interp_cache_stamp)" ] && echo yes || echo no)"
check "and differs between the two choosers" "yes" \
    "$([ "$(interp_call interp_cache_stamp)" != "$(interp_eval 'INTERP_KIND=transform; INTERP_CATALOG_TSV="$OMC_APP_BUNDLE_PATH/Contents/Resources/models.transform.catalog.tsv"; interp_cache_stamp')" ] && echo yes || echo no)"
check "a missing catalog gives no stamp, which never matches" "" \
    "$(interp_eval 'INTERP_CATALOG_TSV=/nonexistent; interp_cache_stamp')"

section "a repo's download size comes from the Hugging Face tree API"
# The only positive control the curl fake has. The response is the shape
# hf_repo_size_bytes parses: plutil -p output of the tree JSON, where an LFS
# entry reports its real size at the top level AND again nested, so only the
# first "size" per object may be counted.
reset_document
fake_answer curl 0 '200'
check "a failed probe reports zero rather than guessing" "0" \
    "$(interp_call hf_repo_size_bytes abracode/does-not-exist)"
check "and curl really was the thing asked" "1" "$(fake_calls curl)"
check "with the repo in the URL" "1" \
    "$(fake_mentions curl 'api/models/abracode/does-not-exist/tree/main')"
# A 404 is the NORMAL case for a planned-but-unpublished catalog entry, so it
# must fail fast rather than burning retries.
reset_document
fake_answer curl 0 '404'
check "a 404 answers zero"        "0" "$(interp_call hf_repo_size_bytes abracode/planned)"
check "after exactly one request" "1" "$(fake_calls curl)"

section "a gguf row's DFlash drafter is priced with it, or the row gets no card"
# The tree answer's shape: an LFS file repeats its size nested, which must count once.
tree="$OMCTEST_WORK/tree.json"
printf '%s' '[{"type":"file","path":"M-Q4.gguf","size":100,"lfs":{"size":100,"oid":"x"}},{"type":"file","path":"dflash-M.gguf","size":7,"lfs":{"size":7}},{"type":"directory","path":"sub"},{"type":"file","path":"README.md","size":2}]' > "$tree"
check "the whole repo"                   "109" "$(interp_call hf_tree_bytes "$tree")"
check "one file"                         "100" "$(interp_call hf_tree_bytes "$tree" M-Q4.gguf)"
check "a model and its drafter"          "107" "$(interp_call hf_tree_bytes "$tree" M-Q4.gguf dflash-M.gguf)"
check "a named file missing prices nothing" "0" "$(interp_call hf_tree_bytes "$tree" M-Q4.gguf missing.gguf)"
check "a directory is not a file"        "0"   "$(interp_call hf_tree_bytes "$tree" sub)"
# The catalog loop, with the network answered by a stand-in: a drafter in the model's repo is
# priced in the same request, one in another repo by its own, and a row whose drafter cannot be
# priced or whose drafter cell is malformed gets no card.
tab="$(printf '\t')"
{
    printf 'fam%sauth%sM-4bit%s30%s4%sgguf%sRepo/M-Q4.gguf%sRepo/dflash-M.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sN-4bit%s30%s4%sgguf%sRepo/N-Q4.gguf%sOther/dflash-N.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sB-4bit%s30%s4%sgguf%sRepo/B-Q4.gguf%sRepo/missing.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sC-4bit%s30%s4%sgguf%sRepo/C-Q4.gguf%sno-slash.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sP-4bit%s30%s4%sgguf%sRepo/P-Q4.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
} > "$OMCTEST_WORK/drafter.catalog.tsv"
stub='hf_repo_file_sizes() {
    printf "%s\n" "$*" >> "$OMCTEST_WORK/size.calls"
    case "$*" in
        "auth/Repo M-Q4.gguf dflash-M.gguf") echo 100 7 ;;
        "auth/Repo N-Q4.gguf") echo 200 ;;
        "auth/Other dflash-N.gguf") echo 9 ;;
        "auth/Repo C-Q4.gguf") echo 50 ;;
        "auth/Repo P-Q4.gguf") echo 60 ;;
        *) echo 0 ;;
    esac
}
INTERP_CATALOG_TSV="$OMCTEST_WORK/drafter.catalog.tsv"
interp_fetch_catalog "$OMCTEST_WORK/drafter.cache"'
/bin/rm -f "$OMCTEST_WORK/size.calls" "$OMCTEST_WORK/drafter.cache"
interp_eval "$stub"
priced="$(/usr/bin/cut -f3,6 "$OMCTEST_WORK/drafter.cache" | /usr/bin/tr '\t\n' ': ')"
check "the cards and their sizes"        "M-4bit:107 N-4bit:209 P-4bit:60 " "$priced"
check "  the same-repo drafter in one request" "1" \
    "$(/usr/bin/grep -c -x -F 'auth/Repo M-Q4.gguf dflash-M.gguf' "$OMCTEST_WORK/size.calls")"
# Each file's own size is kept too: a model another app downloaded is matched by it.
check "  each file's size kept apart"     "M-4bit:100:7 N-4bit:200:9 P-4bit:60: " \
    "$(/usr/bin/cut -f3,7,8 "$OMCTEST_WORK/drafter.cache" | /usr/bin/tr '\t\n' ': ')"
check "a named file missing gives a single 0" "0" \
    "$(interp_eval 'hf_tree_fetch() { /bin/cp "'"$tree"'" "'"$tree"'.copy"; printf "%s" "'"$tree"'.copy"; }; hf_repo_file_sizes auth/Repo M-Q4.gguf missing.gguf')"
check "  and the sizes of named files, in order" "7 100" \
    "$(interp_eval 'hf_tree_fetch() { /bin/cp "'"$tree"'" "'"$tree"'.copy"; printf "%s" "'"$tree"'.copy"; }; hf_repo_file_sizes auth/Repo dflash-M.gguf M-Q4.gguf')"

section "free disk space is counted as Finder counts it, with df as the fallback"
# The reader is replaced by stand-ins (JavaScript for Automation files, run as the app runs the
# real one), so the checks do not depend on this Mac's disk.
reader_says() { # <value the stand-in prints> -> disk_free_bytes with that reader
    printf 'function run(argv) { return "%s"; }\n' "$1" > "$OMCTEST_WORK/reader.js"
    INTERP_VOLUME_READER_JS="$OMCTEST_WORK/reader.js" interp_call disk_free_bytes "$OMCTEST_WORK/not/yet/made"
}
df_free="$(/bin/df -k "$OMCTEST_WORK" | /usr/bin/awk 'NR==2 { print $4 * 1024; exit }')"
# df's figure moves by a few KB between two calls (the test itself writes), so "is df's" means
# within 100 MB of it.
near_df() { # <bytes> -> yes | no
    /usr/bin/awk -v a="$1" -v b="$df_free" 'BEGIN { d = a - b; if (d < 0) d = -d; print (a ~ /^[0-9]+$/ && d < 104857600) ? "yes" : "no" }'
}
check "Finder's figure is used"            "123456789" "$(reader_says 123456789)"
check "no figure falls back to df"         "yes" "$(near_df "$(reader_says '')")"
check "  and so does 0"                    "yes" "$(near_df "$(reader_says 0)")"
check "  and anything not a number"        "yes" "$(near_df "$(reader_says 12a)")"
real_free="$(interp_call disk_free_bytes "$OMCTEST_WORK")"
check "the real reader gives a number"     "1" "$(printf '%s\n' "$real_free" | /usr/bin/grep -c -x '[0-9][0-9]*')"
check "  no smaller than df's"             "yes" \
    "$([ "$real_free" -ge $(( df_free - 104857600 )) ] 2>/dev/null && echo yes || echo no)"

section "Muse Glimmer: its names, and the size each Mac is offered"
check "its display name"          "Muse Glimmer" "$(interp_call family_display_name museglimmer)"
check "  in the transform chooser" "Muse Glimmer" "$(interp_tcall transform_family_display_name museglimmer)"
check "it has a blurb"            "yes" "$([ -n "$(interp_call family_blurb museglimmer)" ] && echo yes || echo no)"
check "  with no character that would break the JSON" "0" \
    "$(interp_call family_blurb museglimmer | /usr/bin/grep -c '["\\]')"
# The catalog's three rows, priced as interp_fetch_catalog prices them: each file plus its drafter
# (Hugging Face sizes, 2026-12-21). The cards per Mac are the curation's contract for the family.
gcache="$(cache_dir)/glimmer-cards.tsv"
/bin/mkdir -p "$(cache_dir)"
{
    printf 'museglimmer\tunsloth\tMuse-Glimmer-1.5-30B-5bit\t30\t5\t%s\n' $(( 19194299168 + 1883987232 ))
    printf 'museglimmer\tunsloth\tMuse-Glimmer-1.5-30B-4bit\t30\t4\t%s\n' $(( 15686273120 + 1883987232 ))
    printf 'museglimmer\tunsloth\tMuse-Glimmer-1.5-30B-3bit\t30\t3\t%s\n' $(( 14115152160 + 1883987232 ))
} > "$gcache"
glimmer_cards() { # <GB> -> "section:bits[:heavy]" per card
    machine_ram_gb "$1"
    interp_eval "INTERP_KIND=transform; interp_curate_models '$gcache'" \
        | /usr/bin/awk -F'\t' '{ sub(/.*-/, "", $4); printf "%s:%s%s ", $1, $4, ($7 == 1 ? ":heavy" : "") }'
}
check "a 16 GB Mac is offered none"   "" "$(glimmer_cards 16)"
check "a 24 GB Mac: 4-bit and 3-bit, both Heavy" "best:4bit:heavy recommended:3bit:heavy " "$(glimmer_cards 24)"
check "a 32 GB Mac: all three"         "best:5bit:heavy recommended:4bit faster:3bit " "$(glimmer_cards 32)"
check "a 48 GB Mac: the 5-bit"         "recommended:5bit " "$(glimmer_cards 48)"
check "the catalog has those three rows, each with the drafter" "3" \
    "$(/usr/bin/awk -F'\t' '$1 == "museglimmer" && $8 == "Muse-Glimmer-1.5-30B-GGUF/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"' \
        "$OMC_APP_BUNDLE_PATH/Contents/Resources/models.transform.catalog.tsv" | /usr/bin/grep -c .)"

section "the download worker fetches a model's drafter with it"
# The real worker, with a fake Hugging Face (helpers/fake_hf_curl.sh) serving trees and files.
HF="$OMCTEST_WORK/hf"
/bin/rm -rf "$HF"
hf_file() { # <author/repo> <path> <bytes>
    /bin/mkdir -p "$(/usr/bin/dirname "$HF/$1/files/$2")"
    /usr/bin/head -c "$3" /dev/zero > "$HF/$1/files/$2"
}
hf_tree() { # <author/repo> <path:bytes>...
    _repo="$1"; shift
    _json="["
    for _entry in "$@"; do
        [ "$_json" = "[" ] || _json="$_json,"
        _json="$_json{\"type\":\"file\",\"path\":\"${_entry%%:*}\",\"size\":${_entry##*:},\"lfs\":{\"size\":${_entry##*:}}}"
    done
    /bin/mkdir -p "$HF/$_repo"
    printf '%s]' "$_json" > "$HF/$_repo/tree.json"
}
hf_file auth/Repo M-Q4.gguf 100
hf_file auth/Repo dflash-M.gguf 7
hf_file auth/Repo N-Q4.gguf 50
hf_file auth/Repo sub/B-Q4.gguf 40
hf_file auth/Other drafters/dflash-N.gguf 9
hf_tree auth/Repo M-Q4.gguf:100 dflash-M.gguf:7 N-Q4.gguf:50 sub/B-Q4.gguf:40 README.md:3
hf_tree auth/Other drafters/dflash-N.gguf:9
{
    printf 'fam%sauth%sM-4bit%s30%s4%sgguf%sRepo/M-Q4.gguf%sRepo/dflash-M.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sN-4bit%s30%s4%sgguf%sRepo/N-Q4.gguf%sOther/drafters/dflash-N.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sB-4bit%s30%s4%sgguf%sRepo/sub/B-Q4.gguf%sRepo/missing.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sC-4bit%s30%s4%sgguf%sRepo/N-Q4.gguf%sGone/dflash-N.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
} > "$OMCTEST_WORK/worker.catalog.tsv"
# Copied and made runnable, as the recorder fakes are: the worker runs its curl directly.
/bin/cp "$TEST_HELPERS/fake_hf_curl.sh" "$OMCTEST_WORK/hf-curl"
/bin/chmod +x "$OMCTEST_WORK/hf-curl"
run_worker() { # <install name>
    INTERP_CURL_TOOL="$OMCTEST_WORK/hf-curl" FAKE_HF_ROOT="$HF" \
        INTERP_TRANSFORM_CATALOG_TSV="$OMCTEST_WORK/worker.catalog.tsv" \
        /bin/sh "$APP_SCRIPTS/interp.download.worker.sh" auth "$1" transform < /dev/null > /dev/null 2>&1
}
/bin/mkdir -p "$(transforms_dir)"          # made by the app at launch; the worker moves into it
run_worker M-4bit
m="$(transforms_dir)/M-4bit"
check "the install is done"              "done" "$(/bin/cat "$(transform_downloads_dir)/M-4bit/state" 2>/dev/null)"
check "  its total counts the drafter"    "107" "$(/bin/cat "$(transform_downloads_dir)/M-4bit/total" 2>/dev/null)"
check "the model is at the top"           "100" "$(/usr/bin/stat -f %z "$m/M-Q4.gguf" 2>/dev/null)"
check "the drafter is in drafter/"        "7" "$(/usr/bin/stat -f %z "$m/drafter/dflash-M.gguf" 2>/dev/null)"
check "  and it is the drafter the app finds" "$m/drafter/dflash-M.gguf" "$(interp_call gguf_drafter_in "$m")"
check "  and not taken for the model"     "$m/M-Q4.gguf" "$(interp_call gguf_file_in "$m")"
check "nothing else from the repo"        "M-Q4.gguf drafter " "$(LC_ALL=C /bin/ls "$m" | /usr/bin/tr '\n' ' ')"
run_worker N-4bit
n="$(transforms_dir)/N-4bit"
check "a drafter from another repo arrives too" "9" "$(/usr/bin/stat -f %z "$n/drafter/dflash-N.gguf" 2>/dev/null)"
check "  fetched from that repo"          "1" \
    "$(/usr/bin/grep -c -x -F 'https://huggingface.co/auth/Other/resolve/main/drafters/dflash-N.gguf' "$HF/calls.log")"
run_worker B-4bit
check "a drafter missing from its repo stops the download" "error" \
    "$(/bin/cat "$(transform_downloads_dir)/B-4bit/state" 2>/dev/null)"
check "  before any file is fetched"      "0" "$(/usr/bin/grep -c 'B-Q4.gguf$' "$HF/calls.log")"
check "  and nothing is installed"        "absent" "$([ -e "$(transforms_dir)/B-4bit" ] && echo present || echo absent)"
check "  and says a retry will not help"  "1" \
    "$(/usr/bin/grep -c 'no longer on Hugging Face' "$(transform_downloads_dir)/B-4bit/message" 2>/dev/null)"
run_worker C-4bit
check "a drafter repo that does not answer asks for a retry" "Could not read the model file list. Click Download to retry." \
    "$(/bin/cat "$(transform_downloads_dir)/C-4bit/message" 2>/dev/null)"
/bin/rm -rf "$HF" "$m" "$n"

section "cumulative: no handler wrote to a view id the window does not declare"
check "no undeclared ids" "" "$(ui_unknown_writes)"
check "the harness detected no misuse" "" "$(ui_errors)"

omctest_end
