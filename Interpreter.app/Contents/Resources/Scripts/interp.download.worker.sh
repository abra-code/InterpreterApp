# interp.download.worker.sh - background model downloader, one per download. UI-DECOUPLED: it
# writes only state files under the model's work dir; a chooser-scoped poller (interp.models.poll)
# reflects that state into whatever chooser window is open, so a download survives closing and
# reopening the chooser. Streams a Hugging Face repo into a staging dir with resumable curl -
# every file for an mlx row, exactly the catalog-named quant file for a gguf row (and its DFlash
# drafter when the row names one, into drafter/; gguf_drafter_in in lib.interp.sh) - then
# atomically moves the finished model into place (writing a license NOTICE.txt beside it where
# the family has one). Interrupted downloads leave staging intact so a later click resumes.
# Not an OMC command.  args: <hf_author> <repo_name> [kind]   kind = translate (default) | transform
#
# State files in the work dir ($DOWNLOADS_DIR/<name>):
#   state   : preparing | downloading | installing | done | error
#   total   : total download size in bytes (once known)
#   message : human error text (when state=error)

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.models.sh"

author="$1"
name="$2"
interp_apply_kind "${3:-translate}"
repo="$author/$name"
dest="$MODELS_DIR/$name"
work="$DOWNLOADS_DIR/$name"
staging="$work/staging"
tab=$(/usr/bin/printf '\t')

# Engine and (for gguf) the single quant file, from the shipped catalog - the download shape
# differs by engine: mlx streams the whole repo, gguf fetches exactly one file. The catalog is
# the authority here because an uninstalled repo has no on-disk shape to detect yet.
engine=mlx; gguf_file=""; drafter_cell=""
cat_row=$(/usr/bin/awk -F"$tab" -v a="$author" -v n="$name" \
    '/^[[:space:]]*#/ { next } $2==a && $3==n { print $6 "\t" $7 "\t" $8; exit }' "$INTERP_CATALOG_TSV")
case "$cat_row" in
    gguf"$tab"*)
        engine=gguf
        gguf_file="${cat_row#gguf$tab}"
        drafter_cell="${gguf_file#*$tab}"
        gguf_file="${gguf_file%%$tab*}" ;;
esac
[ "$engine" = gguf ] && [ -z "$gguf_file" ] && { engine=mlx; drafter_cell=""; }
# A "repo/file.gguf" gguf_file names the REAL Hugging Face repo (the catalog's name column is
# then only the local install name - one GGUF repo holds every quant, so each offered quant
# needs its own install dir). Retarget the enumeration/download repo; dest/work stay on $name.
case "$gguf_file" in
    */*) repo="$author/${gguf_file%%/*}"; gguf_file="${gguf_file#*/}" ;;
esac
# The drafter cell has the same "repo/file.gguf" form, in the same author's account.
drafter_repo=""; drafter_file=""
case "$drafter_cell" in
    ?*/?*) drafter_repo="$author/${drafter_cell%%/*}"; drafter_file="${drafter_cell#*/}" ;;
esac
# A model another app downloaded (lib.interp.sh) without the drafter its row names gets the
# drafter alone, into its folder's drafter/; the model stays where it is.
drafter_only=no
if [ "$engine" = gguf ] && [ -n "$drafter_file" ] && model_is_shared "$dest"; then
    have_drafter="$(gguf_drafter_in "$dest")"
    [ -z "$have_drafter" ] && drafter_only=yes
fi

set_state() { /usr/bin/printf '%s' "$1" > "$work/state.tmp" && /bin/mv "$work/state.tmp" "$work/state"; }
set_err()   { /usr/bin/printf '%s' "$1" > "$work/message"; /bin/rm -f "$work/worker.pid"; set_state error; exit 0; }

/bin/mkdir -p "$staging"
set_state preparing

# A TERM/INT anywhere in the preparing/downloading span (app quit reaps this worker) must leave
# a RESUMABLE record, not a stuck in-flight state: kill the transfer, mark the interruption, and
# let the error state re-enable the card's Download button (staging keeps the partial bytes;
# curl -C - picks them up on the next click). The spawner records our pid in worker.pid so the
# button handler and poller can also detect a worker that died without this trap (SIGKILL).
curlpid=""
cleanup() {
    [ -n "$curlpid" ] && /bin/kill -TERM "$curlpid" 2>/dev/null
    /usr/bin/printf '%s' "Download interrupted. Click Download to resume." > "$work/message"
    /bin/rm -f "$work/worker.pid"
    set_state error
    exit 0
}
trap cleanup TERM INT

# --- enumerate the repo's files ----------------------------------------------
# list_repo_files <repo> <out>: one line per file, path <TAB> size <TAB> repo <TAB> path in staging.
list_repo_files() {
    "$curl_tool" -fsSL --connect-timeout 15 --max-time 60 --retry 3 --retry-delay 2 --retry-all-errors \
        "https://huggingface.co/api/models/$1/tree/main?recursive=true" 2>/dev/null \
        | /usr/bin/plutil -p - 2>/dev/null \
        | /usr/bin/awk -v r="$1" '
            function flush() { if (p != "" && type == "file") print p "\t" (s+0) "\t" r "\t" p }
            /^[[:space:]]*[0-9]+ => \{/ { flush(); p=""; s=""; counted=0; type="" }
            /"path" =>/ { v=$0; sub(/.*"path" => "/,"",v); sub(/".*/,"",v); p=v }
            /"type" =>/ { v=$0; sub(/.*"type" => "/,"",v); sub(/".*/,"",v); type=v }
            /"size" =>/ { if (!counted) { n=$3; gsub(/[^0-9]/,"",n); s=n; counted=1 } }
            END { flush() }' > "$2"
}
list_repo_files "$repo" "$work/files.tsv"

# A gguf install downloads exactly its catalog-named quant file, nothing else from the repo, and
# the row's drafter, which goes to drafter/ under its own name. Both or neither: a model whose
# drafter is not where the catalog says is refused, not installed without it.
if [ "$engine" = gguf ]; then
    /usr/bin/awk -F"$tab" -v f="$gguf_file" '$1==f { print; exit }' "$work/files.tsv" > "$work/files.one"
    if [ -n "$drafter_file" ]; then
        if [ "$drafter_repo" = "$repo" ]; then
            /bin/cp "$work/files.tsv" "$work/files.drafter"
        else
            list_repo_files "$drafter_repo" "$work/files.drafter"
        fi
        drafter_line=$(/usr/bin/awk -F"$tab" -v f="$drafter_file" -v OFS="$tab" \
            '$1==f { $4 = "drafter/" n; print; exit }' n="$(/usr/bin/basename "$drafter_file")" \
            "$work/files.drafter")
        # A list that came back without the drafter means the file is gone, which a retry cannot
        # fix; an empty list is a failed request, which it can.
        drafter_gone=no
        [ -s "$work/files.drafter" ] && drafter_gone=yes
        /bin/rm -f "$work/files.drafter"
        if [ -z "$drafter_line" ]; then
            /bin/rm -f "$work/files.one"
            [ "$drafter_gone" = yes ] && set_err "This model's DFlash drafter, the small companion file that makes it generate faster, is no longer on Hugging Face where Interpreter expects it. The model can be downloaded again after an Interpreter update."
            set_err "Could not read the model file list. Click Download to retry."
        fi
        if [ "$drafter_only" = yes ]; then
            /usr/bin/printf '%s\n' "$drafter_line" > "$work/files.one"
        else
            /usr/bin/printf '%s\n' "$drafter_line" >> "$work/files.one"
        fi
    fi
    /bin/mv "$work/files.one" "$work/files.tsv"
fi

[ -s "$work/files.tsv" ] || set_err "Could not read the model file list. Click Download to retry."
# The model file itself must be there too (the drafter alone is not an install, except beside a
# shared model).
if [ "$engine" = gguf ] && [ "$drafter_only" = no ]; then
    model_listed=$(/usr/bin/awk -F"$tab" -v f="$gguf_file" '$1==f { print "yes"; exit }' "$work/files.tsv")
    [ "$model_listed" = yes ] || set_err "Could not read the model file list. Click Download to retry."
fi

total=$(/usr/bin/awk -F"$tab" '{ t += $2 } END { print t+0 }' "$work/files.tsv")
case "$total" in ''|0|*[!0-9]*) set_err "Could not read the model file list. Click Download to retry." ;; esac
/usr/bin/printf '%s' "$total" > "$work/total"

# Precise disk preflight now that the true total is known.
free=$(disk_free_bytes "$MODELS_DIR")
case "$free" in ''|*[!0-9]*) free=0 ;; esac
if [ "$free" -gt 0 ] && [ "$free" -lt $(( total + total / 10 )) ]; then
    set_err "Not enough free disk space (needs about $(bytes_to_gb "$total"))."
fi

# --- download all files (curl as a waited-on child, killable via the trap set above) ---
set_state downloading

rc=0
while IFS="$tab" read -r p s r l; do
    [ -n "$p" ] || continue
    [ -n "$r" ] || r="$repo"
    [ -n "$l" ] || l="$p"
    # Reject a remote or local path that is absolute or escapes staging (defense against a bad
    # catalog).
    case "$p" in /*) rc=1; break ;; esac
    case "/$p/" in */../*) rc=1; break ;; esac
    case "$l" in /*) rc=1; break ;; esac
    case "/$l/" in */../*) rc=1; break ;; esac
    # Skip an already-complete file: resuming a full file with -C - would 416 under -f. If a
    # leftover partial is somehow LARGER than the now-expected size (upstream changed between a
    # failed attempt and this resume), it can never resume cleanly - drop it and re-fetch whole.
    if [ -f "$staging/$l" ]; then
        have=$(/usr/bin/stat -f %z "$staging/$l" 2>/dev/null)
        [ "$have" = "$s" ] && continue
        [ "$have" -gt "$s" ] 2>/dev/null && /bin/rm -f "$staging/$l"
    fi
    d=$(/usr/bin/dirname "$l")
    /bin/mkdir -p "$staging/$d"
    # --retry-all-errors: LFS weights redirect to the Xet CDN with a short-lived signed URL that
    # intermittently 401s; curl's default --retry ignores 4xx. Each retry re-hits resolve for a
    # FRESH signed URL. -C - resumes any partial bytes.
    "$curl_tool" -fL -C - --retry 8 --retry-delay 2 --retry-all-errors --connect-timeout 30 -sS \
        -o "$staging/$l" "https://huggingface.co/$r/resolve/main/$p" &
    curlpid=$!
    wait "$curlpid"; cst=$?
    curlpid=""
    [ "$cst" -ne 0 ] && { rc=1; break; }
done < "$work/files.tsv"
trap - TERM INT

[ "$rc" != 0 ] && set_err "Download interrupted. Click Download to resume."

# The drafter alone for a shared model: move it into the model folder's drafter/ and finish. The
# folder holds the shared-model record, which stays.
if [ "$drafter_only" = yes ]; then
    set_state installing
    drafter_name="$(/usr/bin/basename "$drafter_file")"
    /bin/mkdir -p "$dest/drafter"
    /bin/mv "$staging/drafter/$drafter_name" "$dest/drafter/$drafter_name"
    mv_rc=$?
    [ "$mv_rc" -eq 0 ] || set_err "Could not save the drafter. Click Download to retry."
    /bin/rm -rf "$staging"
    /bin/rm -f "$work/worker.pid"
    set_state done
    exit 0
fi

# A gguf file that sits in a repo subfolder (gohumanize ships gguf/<file>.gguf) lands in the same
# subfolder of staging; installs are recognized by a .gguf at the top of the model dir, so move it
# up. Only the one catalog-named file was downloaded, so the subfolder is left empty and removed.
if [ "$engine" = gguf ]; then
    case "$gguf_file" in
        */*)
            /bin/mv "$staging/$gguf_file" "$staging/$(/usr/bin/basename "$gguf_file")"
            mvg=$?
            [ "$mvg" -eq 0 ] || set_err "Could not save the model. Click Download to retry."
            /bin/rmdir -p "$staging/$(/usr/bin/dirname "$gguf_file")" 2>/dev/null ;;
    esac
fi

# --- install: move into place atomically, drop the license NOTICE beside it ----
# Per-family license notice: the Gemma families carry the mandatory Gemma notice (only the
# creator credit differs); Hy-MT3 and Hy-MT2 are Apache 2.0 (attribution, no distribution terms to
# reproduce beyond the license pointer). A new family must add its own case here; an
# unrecognized family gets no notice rather than a WRONG one.
if [ "$INTERP_KIND" = transform ]; then
    source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.transform.sh"
    family=$(transform_family_of "$name")
else
    family=$(model_family_of "$name")
fi
case "$family" in
    milmmt)         credit="This model (MiLMMT-46, by Xiaomi, built on Gemma 3) is a Model Derivative distributed under the Gemma Terms of Use." ;;
    translategemma) credit="This model (TranslateGemma, by Google, built on Gemma 3) is a Model Derivative distributed under the Gemma Terms of Use." ;;
    *)              credit="" ;;
esac
set_state installing
/bin/rm -rf "$dest"
/bin/mv "$staging" "$dest"
mv_rc=$?
if [ "$mv_rc" -eq 0 ]; then
    build="$([ "$engine" = gguf ] && echo "GGUF build" || echo "MLX build")"
    if [ -n "$credit" ]; then
        /bin/cat > "$dest/NOTICE.txt" <<NOTICE
Gemma is provided under and subject to the Gemma Terms of Use found at ai.google.dev/gemma/terms

$credit Your use is also subject to the Gemma Prohibited Use Policy at ai.google.dev/gemma/prohibited_use_policy.

$build downloaded from the Hugging Face repository $repo.
NOTICE
    elif [ "$family" = gemma4it ]; then
        /bin/cat > "$dest/NOTICE.txt" <<NOTICE
This model (Gemma 4 12B instruct, by Google) is distributed under the Apache License, Version 2.0 - see apache.org/licenses/LICENSE-2.0

$build downloaded from the Hugging Face repository $repo.
NOTICE
    elif [ "$family" = museglimmer ]; then
        /bin/cat > "$dest/NOTICE.txt" <<NOTICE
This model (Muse Glimmer 1.5 30B, by Meta) and its DFlash drafter are distributed under the Apache License, Version 2.0 - see apache.org/licenses/LICENSE-2.0

$build downloaded from the Hugging Face repository $repo.
NOTICE
    elif [ "$family" = humanizer ] || [ "$family" = gohumanize ]; then
        /bin/cat > "$dest/NOTICE.txt" <<NOTICE
This model ($(family_display_name "$family"), by $author) is distributed under the Apache License, Version 2.0 - see apache.org/licenses/LICENSE-2.0

$build downloaded from the Hugging Face repository $repo.
NOTICE
    elif [ "$family" = hymt3 ] || [ "$family" = hymt ]; then
        /bin/cat > "$dest/NOTICE.txt" <<NOTICE
This model ($(family_display_name "$family"), by Tencent) is distributed under the Apache License, Version 2.0 - see apache.org/licenses/LICENSE-2.0

$build downloaded from the Hugging Face repository $repo.
NOTICE
    fi
    set_state done
else
    set_err "Could not save the model. Click Download to retry."
fi

/bin/rm -f "$work/worker.pid"
exit 0
