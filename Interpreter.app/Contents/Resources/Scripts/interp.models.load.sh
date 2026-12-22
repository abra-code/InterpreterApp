# interp.models.load.sh - backgrounded catalog load for the model chooser. Queries the live
# catalog (models.catalog.tsv x Hugging Face), curates it against this Mac's RAM into grouped
# sections (translation: Best for This Mac / Fast / Other Models; text transform: Best Quality /
# Recommended / Faster), and builds one model CARD per curated row at
# runtime via omc_insert_element. Launched by interp.models.init and interp.models.refresh.
#   args: <chooser_window_uuid> [cached]   (cached: paint the cache's cards and fetch nothing)
# Not an OMC command - run directly via /bin/sh.
#
# Perceived latency is handled twice over: a fresh window WARM-STARTS from the previous load's
# cached curation (cards appear immediately, network refresh continues behind them), and after
# the fetch the cards are rebuilt ONLY when the render signature (curated content + install/
# download state) actually changed - an unchanged Refresh repaints nothing, so no flicker.
#
# Card ids derive from the curated row number (interp_card_base_id), so the download/info
# handlers and the download-state poller reverse-map a view id to its curated row without any
# fixed slot table. Inserted card ids are tracked in the chooser's marker dir so a rebuild
# can remove the previous set before inserting the new one.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.models.sh"

window_uuid="$1"
interp_apply_window_kind
marker="$DOWNLOADS_DIR/.chooser.$window_uuid"

/bin/mkdir -p "$CACHE_DIR" "$marker"

# One load at a time per window: init's load and a Refresh clicked during it (or a fast
# double-Refresh) would otherwise interleave the remove-cards / cards-file / insert-cards
# sequence below - duplicate view ids, orphaned cards. The per-PID cache temps protect the
# DATA files but not the UI mutations, so the whole load is serialized. Losing the click is
# fine: the in-flight load is about to deliver fresh content anyway. The lock dies with the
# window (the marker dir is removed on close), so a hard-killed loader cannot wedge future
# windows.
/bin/mkdir "$marker/rebuild.lock" 2>/dev/null || exit 0
trap '/bin/rmdir "$marker/rebuild.lock" 2>/dev/null' EXIT

# Loading indicator (spinner next to the status text): visible for the whole load, hidden on
# every exit path below.
spinner_done() { "$dialog" "$window_uuid" 911 omc_hide; }
"$dialog" "$window_uuid" 911 omc_show

# The render signature of a curated file: its content plus each row's install/download state.
# Rebuilding only when this changes keeps an unchanged Refresh from flickering, while still
# repainting when a model was installed/removed outside the card poller's view.
render_sig() {   # $1 = curated file
    /bin/cat "$1"
    local _tab=$(/usr/bin/printf '\t') _sec _fam _auth _repo _rest
    while IFS="$_tab" read -r _sec _fam _auth _repo _rest; do
        [ -n "$_repo" ] || continue
        /usr/bin/printf '%s|%s|%s\n' "$_repo" \
            "$(model_install_state "$_auth" "$_repo")" \
            "$(/bin/cat "$DOWNLOADS_DIR/$_repo/state" 2>/dev/null)"
    done < "$1"
}

# Remove the tracked card set and their poller dedup sigs, and hide the section boxes.
remove_cards() {
    if [ -f "$marker/cards" ]; then
        local old_id
        while IFS= read -r old_id; do
            case "$old_id" in ''|*[!0-9]*) continue ;; esac
            "$dialog" "$window_uuid" "$old_id" omc_remove_element
        done < "$marker/cards"
    fi
    /bin/rm -f "$marker/cards" "$marker"/row.*.sig
    local sec_box
    for sec_box in 1100 1200 1300; do
        "$dialog" "$window_uuid" "$sec_box" omc_hide
    done
}

# Insert one card per curated row of $1 and record the inserted ids + render signature.
# (A poller tick landing between remove_cards' sig clear and a card's insert pushes into a
# not-yet-existent id and is lost; for an active download the advancing percent changes the
# sig and re-pushes within a tick, so only a download stalled at an unchanged percent could
# show a blank line until it moves again - accepted.)
insert_cards() {   # $1 = curated file
    local tab=$(/usr/bin/printf '\t')
    local row=0 seen_best=0 seen_box2=0 seen_box3=0
    local sec fam auth repo label size heavy desc
    local container base installed state badge size_text disabled wstate card del_disabled del_help
    local source_phrase="" drafter_bytes=""
    while IFS="$tab" read -r sec fam auth repo label size heavy desc; do
        [ -n "$sec" ] || continue
        row=$((row + 1))
        # The three section boxes take the kind's own section names (see interp_curate_models):
        # translation best/fast/other, text transform best/recommended/faster. A row named for the
        # other kind - a translation cache curated before the cross-family sections - is skipped
        # (its row number still counts, so card ids stay aligned with curated_row).
        case "${INTERP_KIND:-translate}:$sec" in
            *:best)                                container=1102; seen_best=1 ;;
            translate:fast|transform:recommended)  container=1202; seen_box2=1 ;;
            translate:other|transform:faster)      container=1302; seen_box3=1 ;;
            *) continue ;;
        esac

        base=$(interp_card_base_id "$row")

        # own: Interpreter's download; shared: another app's copy, used where it is (lib.interp.sh);
        # shared-no-drafter: such a copy without the DFlash drafter its row names, so the card
        # keeps its Download button, which fetches the drafter alone.
        state="$(model_install_state "$auth" "$repo")"
        installed=0
        [ "$state" = none ] || installed=1
        # A retired model's card is only for an installed copy (interp_retired_cards). A cached
        # curation may still hold one deleted since (in Finder, or while offline); painting it
        # would offer the retired model for download, so it is skipped (its row still counts).
        [ "$installed" = 0 ] && [ "$sec" = other ] && interp_is_retired_repo "$repo" && continue

        badge=""
        if [ "$installed" = 1 ]; then
            badge="Installed"
        elif [ "$heavy" = 1 ]; then
            badge="Heavy"
        fi

        # For a row with an active download, leave the size text AND the button to the download
        # poller (its sig was just cleared, so it re-pushes within a tick); otherwise show the
        # static size line and enable/disable by installed state. An INSTALLED row hides the
        # Download button entirely and shows the reveal/delete icon pair in its place (the two
        # occupy the same ZStack slot; the poller keeps the visibilities in sync afterwards).
        # The interpolated card fields (label, desc, badge, size_text) are catalog/self-generated
        # and MUST stay free of double quotes and backslashes - models.catalog.tsv authors, keep
        # it that way.
        size_text="$label - $(bytes_to_gb "$size")"
        del_disabled=false
        del_help="Delete this model from disk"
        case "$state" in
            shared|shared-no-drafter)
                source_phrase="$(shared_source_phrase "$MODELS_DIR/$repo")"
                size_text="$label - in $source_phrase, used from there"
                del_disabled=true
                del_help="Shared with other apps in $source_phrase. Delete it from the app that downloaded it." ;;
        esac
        if [ "$state" = shared-no-drafter ]; then
            drafter_bytes="$(/usr/bin/awk -F'\t' -v n="$repo" '$3 == n { print $8; exit }' "$CACHE_DIR/catalog.tsv" 2>/dev/null)"
            size_text="$label - in $source_phrase, without its DFlash drafter. Download adds the drafter ($(bytes_to_gb "$drafter_bytes"))."
        fi
        disabled=false
        dl_hidden=false; icons_hidden=true
        wstate=$(/bin/cat "$DOWNLOADS_DIR/$repo/state" 2>/dev/null)
        case "$wstate" in
            preparing|downloading|installing) size_text=""; disabled=true ;;
            *) [ "$installed" = 1 ] && [ "$state" != shared-no-drafter ] && { dl_hidden=true; icons_hidden=false; } ;;
        esac

        # Render the card from the TEMPLATE (Resources/model.card.template.json - readable,
        # diffable JSON) by substituting the per-row ids and text fields. The template cannot
        # be a static ActionUI resource because every row needs its own view ids (the pollers
        # and button handlers reverse-map a clicked id to its curated row via the base+N
        # scheme). Substituted TEXT values are catalog/self-generated and MUST stay free of
        # double quotes, backslashes, pipes, and ampersands: the first two would break the
        # JSON string, the last two the sed replacement below.
        card=$(/usr/bin/sed \
            -e "s|__ID_CARD__|$base|" \
            -e "s|__ID_TITLE__|$((base + 1))|" \
            -e "s|__ID_BADGE__|$((base + 2))|" \
            -e "s|__ID_DESC__|$((base + 3))|" \
            -e "s|__ID_SIZE__|$((base + 4))|" \
            -e "s|__ID_DL__|$((base + 5))|" \
            -e "s|__ID_INFO__|$((base + 6))|" \
            -e "s|__ID_ICONS__|$((base + 7))|" \
            -e "s|__ID_REVEAL__|$((base + 8))|" \
            -e "s|__ID_DELETE__|$((base + 9))|" \
            -e "s|__LABEL__|$label|" \
            -e "s|__BADGE__|$badge|" \
            -e "s|__DESC__|$desc|" \
            -e "s|__SIZE_TEXT__|$size_text|" \
            -e "s|__DL_DISABLED__|$disabled|" \
            -e "s|__DL_HIDDEN__|$dl_hidden|" \
            -e "s|__ICONS_HIDDEN__|$icons_hidden|" \
            -e "s|__DELETE_DISABLED__|$del_disabled|" \
            -e "s|__DELETE_HELP__|$del_help|" \
            "$RESOURCES_DIR/model.card.template.json")

        "$dialog" "$window_uuid" "$container" omc_insert_element "$card"
        /usr/bin/printf '%s\n' "$base" >> "$marker/cards"
    done < "$1"

    [ "$seen_best" = 1 ] && "$dialog" "$window_uuid" 1100 omc_show
    [ "$seen_box2" = 1 ] && "$dialog" "$window_uuid" 1200 omc_show
    [ "$seen_box3" = 1 ] && "$dialog" "$window_uuid" 1300 omc_show

    # The download poller may have pushed a row's state before its card existed (always so in a
    # chooser that waited for Show Models): forget its sigs, so it re-pushes onto the new cards.
    /bin/rm -f "$marker"/row.*.sig

    render_sig "$1" > "$marker/render.sig"
}

# --- warm start: paint the previous load's curation immediately -------------
# Only a curation made from THIS bundle's catalog and rules is painted: curated.stamp holds
# interp_cache_stamp at the time of the last curation. A cache from an older app version may name
# models the catalog has since dropped, or use another version's section names, so it waits for a
# fresh load.
# Models other apps downloaded are found first, so their cards show them installed (sizes from the
# last fetch; the fetch below runs the search again with fresh ones).
interp_find_shared_models

catalog_stamp="$(interp_cache_stamp)"
cached_stamp="$(/bin/cat "$CACHE_DIR/curated.stamp" 2>/dev/null)"
warm=0
if [ -s "$CACHE_DIR/curated.tsv" ] && [ ! -f "$marker/cards" ] \
    && [ -n "$catalog_stamp" ] && [ "$cached_stamp" = "$catalog_stamp" ]; then
    insert_cards "$CACHE_DIR/curated.tsv"
    warm=1
    "$dialog" "$window_uuid" 910 "Checking for updates…"
fi

# A chooser the app opened by itself (interp.models.init, offer mode) gets only the cards an
# earlier check left in the cache: nothing is fetched until the user clicks Show Models.
if [ "${2:-}" = cached ]; then
    [ "$warm" = 1 ] && "$dialog" "$window_uuid" 910 "No model is installed yet. These are the models found last time; Show Models asks Hugging Face again."
    spinner_done
    exit 0
fi

# Two overlapping loads (reopen during a load, or a fast double Refresh) share these cache files,
# so build per-process temp files and move them into place atomically - the last writer wins
# cleanly instead of two writers interleaving lines.
cat_tmp="$CACHE_DIR/catalog.$$.tsv"
cur_tmp="$CACHE_DIR/curated.$$.tsv"
/bin/rm -f "$cat_tmp" "$cur_tmp"

interp_fetch_catalog "$cat_tmp"
fetch_rc=$?
if [ "$fetch_rc" -ne 0 ]; then
    /bin/rm -f "$cat_tmp"
    if [ "$warm" = 1 ]; then
        "$dialog" "$window_uuid" 910 "Offline? Showing the last known models."
    else
        "$dialog" "$window_uuid" 910 "Could not reach the model catalog. Check your connection and click Refresh."
    fi
    spinner_done
    exit 0
fi
/bin/mv "$cat_tmp" "$CACHE_DIR/catalog.tsv"
interp_find_shared_models

interp_curate_models "$CACHE_DIR/catalog.tsv" > "$cur_tmp"
curate_rc=$?
if [ "$curate_rc" -ne 0 ] || [ ! -s "$cur_tmp" ]; then
    /bin/rm -f "$cur_tmp"
    "$dialog" "$window_uuid" 910 "No suitable model fits this Mac's memory. Click Refresh to try again."
    spinner_done
    exit 0
fi

# Rebuild only when the fresh curation would RENDER differently from what is showing.
# Order matters in the rebuild: remove the OLD cards before swapping curated.tsv, because the
# download poller row-maps curated.tsv onto the live cards every tick - swapping first would
# let a tick overlay the NEW file's rows onto the OLD cards for a sub-second wrong pairing.
if [ -f "$marker/cards" ] && [ -f "$marker/render.sig" ] \
    && render_sig "$cur_tmp" | /usr/bin/cmp -s - "$marker/render.sig"; then
    /bin/rm -f "$cur_tmp"
else
    remove_cards
    /bin/mv "$cur_tmp" "$CACHE_DIR/curated.tsv"
    insert_cards "$CACHE_DIR/curated.tsv"
fi
/usr/bin/printf '%s\n' "$catalog_stamp" > "$CACHE_DIR/curated.stamp"

"$dialog" "$window_uuid" 910 ""
spinner_done

exit 0
