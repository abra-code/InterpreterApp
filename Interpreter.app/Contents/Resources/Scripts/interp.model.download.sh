# interp.model.download - a card's Download button was clicked in the chooser. Resolve which
# curated row from the trigger view id (card ids encode the row - see interp_card_base_id),
# do a disk preflight, then spawn the background download worker (which streams the files and
# updates the card via the poller).

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.models.sh"

case "$OMC_ACTIONUI_TRIGGER_VIEW_ID" in ''|*[!0-9]*) exit 0 ;; esac
[ "$OMC_ACTIONUI_TRIGGER_VIEW_ID" -gt 2000 ] 2>/dev/null || exit 0
row=$(interp_card_row_of_id "$OMC_ACTIONUI_TRIGGER_VIEW_ID")
base=$(interp_card_base_id "$row")
badge_id=$((base + 2)); size_id=$((base + 4)); btn_id=$((base + 5))

[ -f "$CACHE_DIR/curated.tsv" ] || exit 0
tab=$(/usr/bin/printf '\t')
line=$(curated_row "$CACHE_DIR/curated.tsv" "$row")
[ -n "$line" ] || exit 0
sec=""; fam=""; author=""; repo=""; label=""; size=""; heavy=""; desc=""
IFS="$tab" read -r sec fam author repo label size heavy desc <<EOF
$line
EOF
[ -n "$repo" ] && [ -n "$author" ] || exit 0

# Already installed (a stale window, or a race): nothing to do. Either engine counts, and so does
# another app's copy (lib.interp.sh) - unless it lacks the DFlash drafter its row names: then the
# worker downloads the drafter alone.
install_state="$(model_install_state "$author" "$repo")"
if [ "$install_state" != none ] && [ "$install_state" != shared-no-drafter ]; then
    "$dialog" "$window_uuid" "$badge_id" "Installed"
    "$dialog" "$window_uuid" "$btn_id" omc_disable
    exit 0
fi

work="$DOWNLOADS_DIR/$repo"
/bin/mkdir -p "$work"

# Serialize the check-claim-spawn against a rapid second click / a reopened window's re-enabled
# button: an atomic mkdir lock makes the "is a download already active?" test and the state claim
# indivisible, so only one worker is ever spawned per staging dir. Held for this handler's whole
# run (released on any exit); once state=preparing is written the state guard covers later clicks.
/bin/mkdir "$work/dispatch.lock" 2>/dev/null || { "$dialog" "$window_uuid" "$btn_id" omc_disable; exit 0; }
trap '/bin/rmdir "$work/dispatch.lock" 2>/dev/null' EXIT

# Already downloading (or installing): the poller is showing its progress; do not start another.
# But an in-flight state whose worker is DEAD (app quit killed it mid-transfer, or a crash) is a
# stuck record, not an active download - fall through and respawn; the worker's curl -C - resumes
# the partial bytes left in staging. Liveness is argv-verified via worker.pid (written below
# under this same dispatch lock, so a click can never see a live worker's state without its pid).
st=$(/bin/cat "$work/state" 2>/dev/null)
case "$st" in
    preparing|downloading|installing)
        if download_worker_alive "$work"; then
            "$dialog" "$window_uuid" "$btn_id" omc_disable; exit 0
        fi ;;
esac

# Disk preflight against the Models volume (need the download plus ~10% slack for the atomic
# move into place). `size` is the catalog's reported total; the worker re-checks precisely.
# A shared model's Download fetches its drafter alone, so only the drafter needs the room.
if [ "$install_state" = shared-no-drafter ]; then
    size="$(/usr/bin/awk -F"$tab" -v n="$repo" '$3 == n { print $8; exit }' "$CACHE_DIR/catalog.tsv" 2>/dev/null)"
fi
case "$size" in ''|*[!0-9]*) size=0 ;; esac
free=$(disk_free_bytes "$MODELS_DIR")
case "$free" in ''|*[!0-9]*) free=0 ;; esac
if [ "$size" -gt 0 ] && [ "$free" -gt 0 ] && [ "$free" -lt $(( size + size / 10 )) ]; then
    "$dialog" "$window_uuid" "$size_id" "Not enough free disk space (needs about $(bytes_to_gb "$size"))."
    exit 0
fi

/usr/bin/printf '%s' preparing > "$work/state"
"$dialog" "$window_uuid" "$btn_id" omc_disable
"$dialog" "$window_uuid" "$size_id" "Preparing download…"

/bin/sh "$DOWNLOAD_WORKER_SCRIPT" "$author" "$repo" "$INTERP_KIND" \
    < /dev/null >> "$DOWNLOADS_DIR/$repo.log" 2>&1 &
/usr/bin/printf '%s' $! > "$work/worker.pid"

exit 0
