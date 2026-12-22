# lib.interp.models.sh - model catalog + RAM-aware curation for the Interpreter model chooser.
# Sourced by the chooser/download handlers. POSIX /bin/sh (bash 3.2). No Python: HF JSON is
# parsed with `plutil -p` + awk.
#
# The candidate set is data-driven: a catalog lists every offered variant across all model
# FAMILIES. The curation turns the machine's RAM and the live per-variant download sizes into
# grouped, outcome-framed SECTIONS rather than exposing params/bit-width:
#   - translation (models.catalog.tsv, in GLOBAL quality order across families): Best for This
#     Mac / Fast / Other Models - one best and one fast pick across families, then one card per
#     other family and size that fits (curate_across_families.awk).
#   - text transform (models.transform.catalog.tsv, best -> smallest within each family):
#     Best Quality / Recommended / Faster with up to one card per family in each section,
#     because its families do different jobs (curate_by_family.awk). For a fixed memory budget,
#     MORE PARAMETERS at modest bits beat FEWER at 8-bit, so a family's recommended pick is its
#     highest-ranked variant at bits <= 6 that fits with comfortable headroom; a Faster pick
#     earns its speed from fewer params, so within the smallest params class the HIGHEST quant
#     that still fits comfortably wins.

[ -n "${__INTERP_MODELS_LIB:-}" ] && return 0
__INTERP_MODELS_LIB=1

INTERP_CATALOG_TSV="$OMC_APP_BUNDLE_PATH/Contents/Resources/models.catalog.tsv"
# Sourced after the kind was applied (lib.interp.sh does it for chooser handlers): keep the
# transform catalog interp_apply_kind chose instead of resetting it to the translation one.
[ "${INTERP_KIND:-translate}" = transform ] \
    && INTERP_CATALOG_TSV="${INTERP_TRANSFORM_CATALOG_TSV:-$OMC_APP_BUNDLE_PATH/Contents/Resources/models.transform.catalog.tsv}"

# The two substitutable binaries this library reaches for. Every handler sources
# lib.interp.sh first, which already defines both to the same thing; they are
# repeated here so that sourcing this file ALONE still yields a working library
# rather than an empty command name - the failure mode of a bare "$curl_tool"
# being a silent success with no output, which reads as an empty catalog.
: "${curl_tool:=${INTERP_CURL_TOOL:-/usr/bin/curl}}"
: "${sysctl_tool:=${INTERP_SYSCTL_TOOL:-/usr/sbin/sysctl}}"

machine_ram_bytes() { "$sysctl_tool" -n hw.memsize 2>/dev/null; }

bytes_to_gb() { /usr/bin/awk -v b="$1" 'BEGIN{ if(b+0<=0){print "?"} else printf "%.1f GB", b/1000000000 }'; }

# Human name of a model family (catalog `family` column value -> display string).
family_display_name() { case "$1" in translategemma) echo "TranslateGemma";; milmmt) echo "MiLMMT-46";; hymt3) echo "Hy-MT3";; hymt) echo "Hy-MT2";; humanizer) echo "Humanizer";; gohumanize) echo "GoHumanize";; gemma4it) echo "Gemma 4";; museglimmer) echo "Muse Glimmer";; *) echo "$1";; esac; }

# One-sentence model-specific guidance for a family, shown on every curated card (prepended to
# the section rationale) and in the info sheet, so a user can pick BETWEEN families, not just
# between sizes. Grounded in translation quality batteries run across the families (the latest
# blind-judged, December 2026): keep these claims in sync with what testing actually showed. Card fields must stay free of double
# quotes and backslashes (they are interpolated into JSON - see insert_cards).
family_blurb() {   # $1 = family
    case "$1" in
        translategemma) echo "Google's all-round translator: fluent, but it got names and facts wrong more often than Hy-MT3 in blind tests." ;;
        milmmt)         echo "Xiaomi's translator: its 4B model was the most accurate small model in blind tests, but it covers fewer languages." ;;
        hymt3)          echo "Tencent's translator: the most accurate in blind tests, in European and Asian languages alike." ;;
        hymt)           echo "Tencent's earlier translator, replaced by the more accurate Hy-MT3: delete it to free its space." ;;
        humanizer)      echo "Rewrites English or Chinese AI-sounding drafts to read as written by a person, keeping the facts." ;;
        gohumanize)     echo "A small, fast English-only rewriter for AI-sounding drafts; leaves more text unchanged." ;;
        gemma4it)       echo "Google's general model: fixes grammar, changes tone or length, simplifies, and humanizes AI-sounding text, in many languages." ;;
        museglimmer)    echo "Meta's larger model for Summarize and Humanize: better than Gemma 4 at both in blind tests but slower, so it downloads with a small DFlash drafter that makes it write about twice as fast." ;;
        *)              echo "" ;;
    esac
}

# Download size (bytes) of a repo's main revision: the whole repo, or - when files are named -
# just those (a GGUF catalog row downloads its quant file, and its drafter, not the repo). Each
# file object in the tree API reports a top-level "size" (the real size, for both LFS weights
# and small files) AND, for LFS files, a duplicate nested lfs."size" - so we count only the
# FIRST "size" per file object (reset at each array-element header `N => {`) to avoid
# double-counting the weights. Prints 0 on failure / nonexistent repo / a named file not in the
# tree (all of them or nothing: a card must not promise a download that then fails).
#
# A nonexistent repo is the NORMAL case for planned-but-unpublished catalog entries, so it must
# fail FAST: --retry-all-errors would burn 3 retries x 2 s on every 404, several times per load.
# One un-retried probe classifies the repo first; only a live repo (200) proceeds to the retried
# fetch, whose --retry-all-errors still covers the transient 401/429s the HF CDN throws.
hf_repo_size_bytes() {   # $1 = author/name, [$2...] = file paths within the repo
    local _url="https://huggingface.co/api/models/$1/tree/main?recursive=true"
    shift

    # mktemp, not a $$-suffixed name: interp_fetch_catalog runs these probes in parallel
    # subshells, which all share the parent's $$ and would clobber one body file.
    local _body=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/interp.tree.XXXXXX") || { echo 0; return 0; }
    # Timeouts are deliberately tight (8 s connect / 20 s total, one short retry round): the
    # chooser blocks its card list on the slowest probe, so on a bad network fast-missing beats
    # slow-complete - a missed row just omits a card until Refresh.
    local _code=$("$curl_tool" -sSL -o "$_body" -w '%{http_code}' --connect-timeout 8 --max-time 20 \
        "$_url" 2>/dev/null)
    case "$_code" in
        200) ;;   # got the tree in one shot - parse it below
        404|403)
            # Repo absent (or gated): a definitive no.
            /bin/rm -f "$_body"; echo 0; return 0 ;;
        *)
            # Transient (429/5xx/network, code 000): retry properly.
            "$curl_tool" -fsSL -o "$_body" --connect-timeout 8 --max-time 30 \
                --retry 2 --retry-delay 1 --retry-all-errors "$_url" 2>/dev/null \
                || { /bin/rm -f "$_body"; echo 0; return 0; } ;;
    esac
    hf_tree_bytes "$_body" "$@"
    /bin/rm -f "$_body"
}

# The bytes of a tree API answer (a JSON file): every file in it, or only the files named, and 0
# when a named file is not in it (hf_tree_bytes.awk says how the answer is read).
hf_tree_bytes() {   # $1 = tree JSON file, [$2...] = file paths within the repo
    local _tree="$1"
    shift
    # Tab-separated: macOS awk refuses a newline in a -v value, and no file path holds a tab.
    local _tab="$(/usr/bin/printf '\t')"
    local _want="" _name
    for _name in "$@"; do
        _want="$_want$_name$_tab"
    done
    /usr/bin/plutil -p "$_tree" 2>/dev/null \
        | /usr/bin/awk -v want="$_want" -f "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/hf_tree_bytes.awk"
}

# Fetch each catalog variant's size into a cache file (existing repos only):
#   family <TAB> author <TAB> repo <TAB> params <TAB> bits <TAB> size_bytes
# A repo the API does not know (a planned-but-unpublished conversion) is skipped silently.
# Succeeds (0) if at least one variant exists.
#
# The per-repo probes run in PARALLEL subshells (each writing its own .part file, reassembled
# in catalog order afterwards): sequentially, the chooser's blank time was the SUM of the
# probes - ~1.5 s when the network is good, but a single flaky probe (timeout/retry, up to
# ~30 s) stalled everything behind it. In parallel the wall time is one probe, worst case one
# slow one. Each subshell does one small curl + awk; with a catalog of ~10 rows the process
# burst is trivial.
interp_fetch_catalog() {   # $1 = output cache file
    local _out="$1" _tab=$(/usr/bin/printf '\t')
    local _fam _auth _name _par _bits _eng _gf _dr _i=0 _n
    /bin/rm -f "$_out" "$_out".*.part 2>/dev/null
    : > "$_out"
    # Columns 6/7 (engine, gguf_file) are optional - a 5-column mlx row reads them as empty. A
    # gguf row prices ONLY its named quant file (that is all the worker downloads); the cache
    # keeps the original 6-column shape because nothing downstream needs the engine - installs
    # are engine-detected by shape, and the worker re-reads the catalog for the file name.
    # Column 8, a gguf row's DFlash drafter ("repo/file.gguf" like column 7), is downloaded with
    # the model, so its size is part of the card's.
    while IFS="$_tab" read -r _fam _auth _name _par _bits _eng _gf _dr; do
        case "$_fam" in ''|'#'*) continue ;; esac
        [ -n "$_auth" ] && [ -n "$_name" ] || continue
        [ "$_eng" = gguf ] || { _gf=""; _dr=""; }
        _i=$((_i + 1))
        (
            # A gguf_file of the form "repo/file.gguf" prices that file in THAT repo (col 3 is
            # then just the install name); without a "/" the row's own name column is the repo.
            # A malformed "Repo/" (empty file component) yields NO card - pricing the whole repo
            # would show a plausible size for a row whose download must then fail.
            _repo="$_auth/$_name"
            case "$_gf" in
                */*) _repo="$_auth/${_gf%%/*}"; _gf="${_gf#*/}"
                     [ -n "$_gf" ] || exit 0 ;;
            esac
            # A drafter that cannot be priced (a malformed cell, a file not in its repo) gives NO
            # card either: the worker would download the model and then fail on the drafter.
            _dr_repo=""
            _dr_file=""
            if [ -n "$_dr" ]; then
                case "$_dr" in */*) ;; *) exit 0 ;; esac
                _dr_repo="$_auth/${_dr%%/*}"
                _dr_file="${_dr#*/}"
                [ -n "${_dr%%/*}" ] && [ -n "$_dr_file" ] || exit 0
            fi
            if [ -n "$_dr_file" ] && [ -n "$_gf" ] && [ "$_dr_repo" = "$_repo" ]; then
                _sz=$(hf_repo_size_bytes "$_repo" "$_gf" "$_dr_file")    # one request for both
            else
                _sz=$(hf_repo_size_bytes "$_repo" ${_gf:+"$_gf"})
                [ -n "$_sz" ] && [ "$_sz" -gt 0 ] 2>/dev/null || exit 0
                if [ -n "$_dr_file" ]; then
                    _dsz=$(hf_repo_size_bytes "$_dr_repo" "$_dr_file")
                    [ -n "$_dsz" ] && [ "$_dsz" -gt 0 ] 2>/dev/null || exit 0
                    _sz=$(( _sz + _dsz ))
                fi
            fi
            [ -n "$_sz" ] && [ "$_sz" -gt 0 ] 2>/dev/null || exit 0
            /usr/bin/printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$_fam" "$_auth" "$_name" "$_par" "$_bits" "$_sz" > "$_out.$_i.part"
        ) &
    done < "$INTERP_CATALOG_TSV"
    wait
    _n=$_i
    _i=0
    while [ "$_i" -lt "$_n" ]; do
        _i=$((_i + 1))
        [ -f "$_out.$_i.part" ] || continue
        /bin/cat "$_out.$_i.part" >> "$_out"
        /bin/rm -f "$_out.$_i.part"
    done
    [ -s "$_out" ]
}

# Curate the cached catalog for this machine's RAM. Emits, tab-separated, one row per CARD:
#   section <TAB> family <TAB> author <TAB> repo <TAB> label <TAB> size_bytes <TAB> heavy(1/0) <TAB> description
# rows grouped by section in display order. Which sections, and how a row lands in one, depends on
# the chooser's kind:
#   - translation: best, fast, other - ACROSS families, from the catalog's global quality order.
#     The rules are in curate_across_families.awk.
#   - text transform: best, recommended, faster - PER family, as follows. Within a section,
#     catalog family order. Each family contributes at most one card per section, and a
#     variant appears in exactly one section. Fewer offerable variants yield fewer rows; a
#     family with nothing offerable contributes none. The program is curate_by_family.awk.
#
# Text transform memory model (all vs hw.memsize R): estimated peak = weights*1.15 + 1.5 GB (short-context
# KV/activations + runtime). OFFER if peak <= 92% R (it will load - below mlx-agent's 0.90
# weights gate - and leave the OS room). HEAVY (a caveat, still offered) if peak > 70% R.
# COMFORTABLE (eligible to be a recommended pick) if peak <= 55% R. Per family (variants in
# catalog order = best first): recommended = first comfortable 4-bit, else the second
# offerable (or the only one); best = the first offerable when it is not the recommended
# pick; faster = within the smallest-params offerable class, the first (= highest-quant)
# comfortable variant, else that class's smallest - when not already used.
interp_curate_models() {   # $1 = cache file from interp_fetch_catalog
    local _cache="$1" _tab=$(/usr/bin/printf '\t')
    local _sec _idx _heavy _fam _auth _repo _par _bits _size _desc
    [ -s "$_cache" ] || return 1
    local _ram=$(machine_ram_bytes); [ "$_ram" -gt 0 ] 2>/dev/null || return 1

    # Per-process side channel for the awk-emitted ROW records: two concurrent curations (a fast
    # double-Refresh, or a reopen mid-load) would otherwise both write and read this one fixed
    # file and see each other's truncated rows.
    local _rows="${_cache}.$$.rows"

    local _prog="$(interp_curation_program)"
    /usr/bin/awk -F'\t' -v ram="$_ram" -f "$_prog" "$_cache" 2>"$_rows" | while IFS="$_tab" read -r _sec _idx _heavy; do
        _fam=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $3; exit}' "$_rows")
        _auth=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $4; exit}' "$_rows")
        _repo=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $5; exit}' "$_rows")
        _par=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $6; exit}' "$_rows")
        _bits=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $7; exit}' "$_rows")
        _size=$(/usr/bin/awk -F'\t' -v i="$_idx" '$1=="ROW" && $2==i {print $8; exit}' "$_rows")
        # The card description is the family blurb ALONE: the section rationale is stated once
        # under each section header (ids 1103/1203/1303: models.window.json for translation,
        # interp.tmodels.init.sh for text transform), not repeated on every card; the Heavy badge
        # plus the subtitle of the section that can hold a Heavy card carry the memory caveat.
        _desc=$(family_blurb "$_fam")
        /usr/bin/printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$_sec" "$_fam" "$_auth" "$_repo" "$(catalog_card_label "$_fam" "$_par" "$_bits")" "$_size" "$_heavy" "$_desc"
    done
    /bin/rm -f "$_rows"
    [ -n "$(interp_retired_tsv)" ] && interp_retired_cards
    return 0
}

# The curation program for the chooser's kind. Translation curates ACROSS families (one best and
# one fast pick for this Mac, then the rest); text transform curates PER family, because its
# families do different jobs. Both share interp_curate_models' shell tail: cards on stdout, ROW
# records on the side channel. The load handler also stamps its cache with this program's
# checksum, so a release that changes the rules does not repaint an old curation.
interp_curation_program() {
    if [ "${INTERP_KIND:-translate}" = transform ]; then
        /usr/bin/printf '%s' "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/curate_by_family.awk"
    else
        /usr/bin/printf '%s' "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/curate_across_families.awk"
    fi
}

# Translation models no longer offered (models.retired.tsv), kept so an installed copy still gets
# a card (interp_retired_cards); text transform has none, so this prints nothing for it. Decided
# at call time, because the load handler applies the window's kind after sourcing this file.
interp_retired_tsv() {
    [ "${INTERP_KIND:-translate}" = transform ] && return 0
    /usr/bin/printf '%s' "$OMC_APP_BUNDLE_PATH/Contents/Resources/models.retired.tsv"
}

# True when an install name is a row of models.retired.tsv (translation only).
interp_is_retired_repo() {   # $1 = repo (install name)
    local _list="$(interp_retired_tsv)"
    [ -n "$_list" ] || return 1
    local _hit
    _hit=$(/usr/bin/awk -F'\t' -v n="$1" '!/^[[:space:]]*#/ && $3 == n { print 1; exit }' "$_list" 2>/dev/null)
    [ -n "$_hit" ]
}

# The stamp of everything a curation is made from in this bundle: the catalog, the curation
# program and the retired list. A cached curated.tsv is painted at warm start only when it was
# made under the same stamp (interp.models.load.sh). Prints nothing when the catalog or the
# program is missing, which never matches.
interp_cache_stamp() {
    local _prog="$(interp_curation_program)"
    local _list="$(interp_retired_tsv)"
    [ -f "$INTERP_CATALOG_TSV" ] && [ -f "$_prog" ] || return 0
    /bin/cat "$INTERP_CATALOG_TSV" "$_prog" ${_list:+"$_list"} 2>/dev/null \
        | /usr/bin/cksum
}

# The card label for a catalog row: "Hy-MT3 7B (8-bit)". A mixture-of-experts row gives params
# as <total>A<active> (30A3), labeled 30B-A3B.
catalog_card_label() {   # $1 = family, $2 = params, $3 = bits
    local _plabel
    case "$2" in
        *A*) _plabel="${2%%A*}B-A${2#*A}B" ;;
        *)   _plabel="${2}B" ;;
    esac
    /usr/bin/printf '%s %s (%s-bit)' "$(family_display_name "$1")" "$_plabel" "$3"
}

# One Other Models card per INSTALLED model of models.retired.tsv: the catalog no longer offers
# it, so without this card its Info sheet and Delete button would be unreachable and the user
# would have to find its folder in Finder to free the space. The size is what is on disk (the
# model is installed, so nothing is downloaded); the card is never Heavy, because it is not
# being recommended.
interp_retired_cards() {
    local _tab=$(/usr/bin/printf '\t')
    local _fam _auth _repo _par _bits _rest _size
    local _list="$(interp_retired_tsv)"
    [ -f "$_list" ] || return 0
    /usr/bin/awk '!/^[[:space:]]*#/ && NF' "$_list" \
        | while IFS="$_tab" read -r _fam _auth _repo _par _bits _rest; do
        model_installed_at "$MODELS_DIR/$_repo" || continue
        _size=$(/usr/bin/find "$MODELS_DIR/$_repo/" -type f -exec /usr/bin/stat -f %z {} + 2>/dev/null \
            | /usr/bin/awk '{ s += $1 } END { printf "%.0f", s }')
        /usr/bin/printf 'other\t%s\t%s\t%s\t%s\t%s\t0\t%s\n' \
            "$_fam" "$_auth" "$_repo" "$(catalog_card_label "$_fam" "$_par" "$_bits")" "$_size" "$(family_blurb "$_fam")"
    done
}

# True when the download worker recorded in a work dir is still running. The spawner writes the
# worker's pid to worker.pid; argv is re-verified so a recycled pid is never mistaken for a live
# worker. A missing/invalid pid file counts as dead - which also classifies work dirs from
# before this file existed as resumable, exactly right.
download_worker_alive() {   # $1 = work dir
    local _pid=$(/bin/cat "$1/worker.pid" 2>/dev/null)
    case "$_pid" in ''|*[!0-9]*) return 1 ;; esac
    # The pattern is derived from the spawned script rather than hardcoded, so a
    # substituted worker (the test seam) and this check cannot disagree about
    # what a live download looks like.
    local _leaf="$(/usr/bin/basename "${DOWNLOAD_WORKER_SCRIPT:-interp.download.worker.sh}")"
    case "$(/bin/ps -p "$_pid" -o args= 2>/dev/null)" in
        *"$_leaf"*) return 0 ;;
    esac
    return 1
}

# Look up one curated card row by its 1-based row number. Prints the row (8 tab-separated
# fields) or nothing. Card view ids encode this row number - see interp_card_base_id.
# INVARIANT: interp_curate_models emits exactly one non-empty line per card, so the row number
# the card builders/pollers count equals the raw line number this sed uses. Anything that adds
# blank/comment lines to curated.tsv must also teach this lookup to skip them.
curated_row() {   # $1 = curated tsv, $2 = 1-based row
    case "$2" in ''|*[!0-9]*) return 0 ;; esac
    /usr/bin/sed -n "${2}p" "$1"
}

# The chooser builds one card per curated row at runtime (omc_insert_element); all of a
# card's view ids derive from its row number so handlers can reverse-map a trigger id:
#   base = 2000 + row*10 ; title=base+1 badge=base+2 desc=base+3 size=base+4
#   download-button=base+5 info-button=base+6
interp_card_base_id() { echo $(( 2000 + $1 * 10 )); }
interp_card_row_of_id() { echo $(( ($1 - 2000) / 10 )); }
