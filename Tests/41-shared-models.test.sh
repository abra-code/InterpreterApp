#!/bin/sh
# Tests/41-shared-models.test.sh - catalog models that other apps downloaded.
#
# Hugging Face's tools and Cadabra keep models in the Hugging Face cache, LM Studio in its own
# folder. Interpreter uses such a model where it is: it never copies or links it, and never
# deletes it, because other apps use it. Its own folder for the model holds only a record of where
# the model is (lib.interp.sh, SHARED_MODEL_RECORD).
#
# The hazards, in order: deleting another app's model; taking a half-written file, or another build
# under the same name, for the model; and a record that outlives its model. The shared folders here
# are stand-ins under the test's work directory (lib.test.interp.sh), never the real ones.
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.interp.sh"

HUB="$INTERP_HF_HUB_DIR"
LMS="$INTERP_LMSTUDIO_MODELS_DIR"
tab="$(printf '\t')"

# A file of exactly <bytes> zero bytes at <path>.
make_bytes() { # <path> <bytes>
    /bin/mkdir -p "$(/usr/bin/dirname "$1")"
    /usr/bin/head -c "$2" /dev/zero > "$1"
}

# A Hugging Face cache file as Hugging Face's own tools leave it: the snapshot entry is a
# symbolic link to a blob. Prints the snapshot path.
hub_file() { # <author> <repo> <path in repo> <bytes>
    local snap="$HUB/models--$1--$2/snapshots/0123abcd"
    local blob="$HUB/models--$1--$2/blobs/$(printf '%s' "$3" | /usr/bin/cksum | /usr/bin/cut -d' ' -f1)"
    make_bytes "$blob" "$4"
    /bin/mkdir -p "$(/usr/bin/dirname "$snap/$3")"
    /bin/ln -sf "$blob" "$snap/$3"
    printf '%s' "$snap/$3"
}

clear_shared() { /bin/rm -rf "$HUB" "$LMS"; /bin/mkdir -p "$HUB" "$LMS"; }

# The translation catalog the search reads in these sections (the library call names it), and
# the cache of Hugging Face sizes it matches files against.
catalog="$OMCTEST_WORK/shared.catalog.tsv"
{
    printf '# a comment row\n'
    printf 'hymt3%stencent%sHy-MT3-7B-4bit%s7%s4%sgguf%sHy-MT3-7B-GGUF/Hy-MT3-7B-Q4_K_M.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sM-4bit%s30%s4%sgguf%sRepo/M-Q4.gguf%sRepo/dflash-M.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'translategemma%smlx-community%stranslategemma-4b-it-4bit%s4%s4\n' "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sEvil-4bit%s30%s4%sgguf%sRepo/../../etc/E.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
} > "$catalog"
write_sizes() {
    /bin/mkdir -p "$(cache_dir)"
    {
        printf 'hymt3\ttencent\tHy-MT3-7B-4bit\t7\t4\t100\t100\t\n'
        printf 'fam\tauth\tM-4bit\t30\t4\t107\t100\t7\n'
        printf 'translategemma\tmlx-community\ttranslategemma-4b-it-4bit\t4\t4\t500\n'
        printf 'fam\tauth\tEvil-4bit\t30\t4\t9\t9\t\n'
    } > "$(cache_dir)/catalog.tsv"
}
find_shared() { interp_eval "INTERP_CATALOG_TSV='$catalog'; interp_find_shared_models"; }
record() { /bin/cat "$(models_dir)/$1/shared-model.txt" 2>/dev/null; }

section "a GGUF file in the Hugging Face cache is found, by its exact size"
reset_document
clear_shared
write_sizes
hy="$(hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100)"
find_shared
check "its folder records where it is" "model=$hy
source=Hugging Face" "$(record Hy-MT3-7B-4bit)"
d="$(models_dir)/Hy-MT3-7B-4bit"
check "it counts as installed"       "yes" "$(interp_is model_installed_at "$d")"
check "  as another app's copy"      "yes" "$(interp_is model_is_shared "$d")"
check "  not as Interpreter's own"   "no"  "$(interp_is model_own_install_at "$d")"
check "its engine is gguf"           "gguf" "$(interp_call model_engine_of "$d")"
check "the file llama-server loads is the shared one" "$hy" "$(interp_call gguf_file_in "$d")"
check "the folder holds only the record" "shared-model.txt" "$(LC_ALL=C /bin/ls "$d" | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"
check "nothing was linked" "0" "$(/usr/bin/find "$(models_dir)" -type l | /usr/bin/grep -c .)"
# The memory budget must see the real size, not the record's few bytes.
check "its size is the shared file's" "yes" \
    "$([ "$(interp_call model_bytes "$d")" -ge 100 ] 2>/dev/null && echo yes || echo no)"
check "the main window lists it" "1" "$(interp_call list_model_dirs | /usr/bin/grep -c '/Hy-MT3-7B-4bit$')"

section "a file that is not the catalog's is not taken for it"
reset_document
clear_shared
write_sizes
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 99 >/dev/null
find_shared
check "a different size (another build, or a file still being written) matches nothing" "absent" \
    "$([ -e "$(models_dir)/Hy-MT3-7B-4bit" ] && echo present || echo absent)"
/bin/rm -f "$(cache_dir)/catalog.tsv"
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100 >/dev/null
find_shared
check "nor any file before Hugging Face's sizes are known" "absent" \
    "$([ -e "$(models_dir)/Hy-MT3-7B-4bit" ] && echo present || echo absent)"
write_sizes
make_bytes "$LMS/auth/Repo/../../etc/E.gguf" 9
find_shared
check "a catalog path that climbs out of the folder is not followed" "absent" \
    "$([ -e "$(models_dir)/Evil-4bit" ] && echo present || echo absent)"
# The positive control for the three above: the same catalog and cache do find the right file.
find_shared
check "while the right file is found" "yes" "$(interp_is model_is_shared "$(models_dir)/Hy-MT3-7B-4bit")"

section "LM Studio's folder, and a drafter beside the model"
reset_document
clear_shared
write_sizes
make_bytes "$LMS/auth/Repo/M-Q4.gguf" 100
make_bytes "$LMS/auth/Repo/dflash-M.gguf" 7
find_shared
m="$(models_dir)/M-4bit"
check "LM Studio's copy is found" "model=$LMS/auth/Repo/M-Q4.gguf
drafter=$LMS/auth/Repo/dflash-M.gguf
source=LM Studio" "$(record M-4bit)"
check "the drafter llama-server gets is the one beside it" "$LMS/auth/Repo/dflash-M.gguf" \
    "$(interp_call gguf_drafter_in "$m")"
check "the card says where it is" "LM Studio's folder" "$(interp_call shared_source_phrase "$m")"
check "its state for the card"    "shared" "$(interp_eval "INTERP_CATALOG_TSV='$catalog'; model_install_state auth M-4bit")"
check "the size counts the drafter beside it" "yes" \
    "$([ "$(interp_call model_bytes "$m")" -ge 107 ] 2>/dev/null && echo yes || echo no)"
/bin/rm -f "$LMS/auth/Repo/dflash-M.gguf"
make_bytes "$LMS/auth/Repo/dflash-M.gguf" 6
find_shared
check "a drafter of the wrong size is left out" "model=$LMS/auth/Repo/M-Q4.gguf
source=LM Studio" "$(record M-4bit)"
check "  and the card offers the drafter alone" "shared-no-drafter" \
    "$(interp_eval "INTERP_CATALOG_TSV='$catalog'; model_install_state auth M-4bit")"
check "  while the model itself runs"  "yes" "$(interp_is model_installed_at "$m")"
# A drafter of Interpreter's own, downloaded for the shared model, is the one used.
make_bytes "$m/drafter/dflash-M.gguf" 7
check "a drafter Interpreter downloaded for it is used" "$m/drafter/dflash-M.gguf" \
    "$(interp_call gguf_drafter_in "$m")"
check "  and the card no longer offers one" "shared" \
    "$(interp_eval "INTERP_CATALOG_TSV='$catalog'; model_install_state auth M-4bit")"

section "a record goes when its model does, and Interpreter's own download wins"
reset_document
clear_shared
write_sizes
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100 >/dev/null
find_shared
/bin/rm -rf "$HUB/models--tencent--Hy-MT3-7B-GGUF"
d="$(models_dir)/Hy-MT3-7B-4bit"
check "a model deleted elsewhere no longer counts, before any search" "no" "$(interp_is model_installed_at "$d")"
find_shared
check "and the search removes its folder" "absent" "$([ -e "$d" ] && echo present || echo absent)"
# A folder that also holds a drafter Interpreter downloaded keeps it.
make_bytes "$LMS/auth/Repo/M-Q4.gguf" 100
find_shared
make_bytes "$(models_dir)/M-4bit/drafter/dflash-M.gguf" 7
/bin/rm -f "$LMS/auth/Repo/M-Q4.gguf"
find_shared
check "a drafter of Interpreter's own is kept" "yes" \
    "$([ -f "$(models_dir)/M-4bit/drafter/dflash-M.gguf" ] && echo yes || echo no)"
check "  but the record goes" "absent" \
    "$([ -e "$(models_dir)/M-4bit/shared-model.txt" ] && echo present || echo absent)"
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100 >/dev/null
find_shared
make_bytes "$d/Hy-MT3-7B-Q4_K_M.gguf" 100
check "with its own download beside the record, Interpreter's copy is used" "$d/Hy-MT3-7B-Q4_K_M.gguf" \
    "$(interp_call gguf_file_in "$d")"
find_shared
check "  and the search drops the record" "absent" \
    "$([ -e "$d/shared-model.txt" ] && echo present || echo absent)"

section "a fetch that missed a row keeps the model it already found"
# A row whose Hugging Face probe failed (a 429, a timeout) is left out of the size cache; the
# model found with the sizes of an earlier fetch must not vanish from the main windows for that.
reset_document
clear_shared
write_sizes
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100 >/dev/null
find_shared
d="$(models_dir)/Hy-MT3-7B-4bit"
/usr/bin/grep -v '^hymt3' "$(cache_dir)/catalog.tsv" > "$OMCTEST_WORK/sizes.tmp"
/bin/mv "$OMCTEST_WORK/sizes.tmp" "$(cache_dir)/catalog.tsv"
find_shared
check "its record is kept"            "yes" "$(interp_is model_is_shared "$d")"
/bin/rm -rf "$HUB/models--tencent--Hy-MT3-7B-GGUF"
find_shared
check "  until the model itself goes" "absent" "$([ -e "$d" ] && echo present || echo absent)"

section "catalog names that climb out of the shared folders are not followed"
reset_document
clear_shared
make_bytes "$LMS/auth/M-Q4.gguf" 100
make_bytes "$LMS/auth/Repo/M-Q4.gguf" 100
check "an author with a slash"  "" "$(interp_call shared_gguf_find 'auth/Repo' . M-Q4.gguf 100)"
check "a repo of .."            "" "$(interp_call shared_gguf_find auth/Repo .. M-Q4.gguf 100)"
check "while plain names are followed" "LM Studio${tab}$LMS/auth/Repo/M-Q4.gguf" \
    "$(interp_call shared_gguf_find auth Repo M-Q4.gguf 100)"

section "an MLX model is found only when it is whole"
reset_document
clear_shared
write_sizes
snap="$HUB/models--mlx-community--translategemma-4b-it-4bit/snapshots/feed"
/bin/mkdir -p "$snap"
printf '{"model_type":"gemma3"}' > "$snap/config.json"
printf '{}' > "$snap/tokenizer.json"
printf '{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}' \
    > "$snap/model.safetensors.index.json"
make_bytes "$snap/model-00001-of-00002.safetensors" 10
find_shared
t="$(models_dir)/translategemma-4b-it-4bit"
check "a weight file missing: not found" "absent" "$([ -e "$t" ] && echo present || echo absent)"
make_bytes "$snap/model-00002-of-00002.safetensors" 10
find_shared
check "every weight file there: found" "model=$snap
source=Hugging Face" "$(record translategemma-4b-it-4bit)"
check "its engine is mlx"                "mlx" "$(interp_call model_engine_of "$t")"
check "the engine loads the shared folder" "$snap" "$(interp_call model_weights_dir "$t")"
check "a folder of Interpreter's own loads itself" "$(models_dir)/x" "$(interp_call model_weights_dir "$(models_dir)/x")"

section "the shared folders are only read"
reset_document
clear_shared
write_sizes
hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100 >/dev/null
make_bytes "$LMS/auth/Repo/M-Q4.gguf" 100
before="$(/usr/bin/find "$HUB" "$LMS" -exec /usr/bin/stat -f '%N %z %m' {} + | LC_ALL=C /usr/bin/sort)"
find_shared
find_shared
check "nothing in them changed" "$before" \
    "$(/usr/bin/find "$HUB" "$LMS" -exec /usr/bin/stat -f '%N %z %m' {} + | LC_ALL=C /usr/bin/sort)"

section "Delete never removes a shared model"
reset_document
clear_shared
write_sizes
hy="$(hub_file tencent Hy-MT3-7B-GGUF Hy-MT3-7B-Q4_K_M.gguf 100)"
find_shared
machine_ram_gb 32
omc_control_defaults models.window
omc_run interp.models.init
printf '%s' Hy-MT3-7B-4bit > "$(chooser_marker)/pending.delete"
omc_run interp.models.delete.confirm
check "the shared file is still there" "yes" "$([ -f "$hy" ] && echo yes || echo no)"
check "and so is its record"           "yes" "$([ -f "$(models_dir)/Hy-MT3-7B-4bit/shared-model.txt" ] && echo yes || echo no)"
# The positive control: the same confirm does delete a model of Interpreter's own.
make_gguf_model own-model >/dev/null
printf '%s' own-model > "$(chooser_marker)/pending.delete"
omc_run interp.models.delete.confirm
check "while a model of Interpreter's own is deleted" "absent" \
    "$([ -e "$(models_dir)/own-model" ] && echo present || echo absent)"
write_curated_row() { /bin/mkdir -p "$(cache_dir)"; printf '%s\n' "$1" | /usr/bin/tr '|' '\t' > "$(cache_dir)/curated.tsv"; }
write_curated_row "fast|hymt3|tencent|Hy-MT3-7B-4bit|Hy-MT3 7B (4-bit)|100|0|Fast."
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 9 ))"
omc_run interp.models.delete
check "the trash button handler asks nothing" "0" "$(alerts_count)"
check "  and stashes nothing to delete" "absent" \
    "$([ -e "$(chooser_marker)/pending.delete" ] && echo present || echo absent)"
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 8 ))"
omc_run interp.models.reveal
check "the folder button shows the shared file" "-R
$hy" "$(fake_argv open "$(fake_calls open)")"
omc_trigger "$(( $(interp_call interp_card_base_id 1) + 6 ))"
omc_run interp.models.info
check "the info sheet says where it is" "yes" "$(contains "$(ui_value 4010)" "**Found in the Hugging Face folder:** $hy")"
check "  and that Interpreter never deletes it" "yes" "$(contains "$(ui_value 4010)" "never deletes it")"
omc_run interp.models.cancel

section "the cards: shared models are installed, their trash disabled with the reason"
# The real loader in cached mode, in a Text Transform chooser (its marker dir sets the kind), with
# a catalog of three rows: shared with its drafter, shared without it, and Interpreter's own.
reset_document
clear_shared
tcat="$OMCTEST_WORK/shared.tcatalog.tsv"
{
    printf 'fam%sauth%sA-4bit%s30%s4%sgguf%sRepo/A-Q4.gguf%sRepo/dflash-A.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sB-4bit%s30%s4%sgguf%sRepo/B-Q4.gguf%sRepo/dflash-B.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
    printf 'fam%sauth%sC-4bit%s30%s4%sgguf%sRepo/C-Q4.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
} > "$tcat"
/bin/mkdir -p "$(transform_cache_dir)" "$(transforms_dir)" "$(transform_chooser_marker)"
{
    printf 'fam\tauth\tA-4bit\t30\t4\t107\t100\t7\n'
    printf 'fam\tauth\tB-4bit\t30\t4\t2000000107\t100\t2000000007\n'
    printf 'fam\tauth\tC-4bit\t30\t4\t100\t100\t\n'
} > "$(transform_cache_dir)/catalog.tsv"
hub_file auth Repo A-Q4.gguf 100 >/dev/null
hub_file auth Repo dflash-A.gguf 7 >/dev/null
hub_file auth Repo B-Q4.gguf 100 >/dev/null
make_bytes "$(transforms_dir)/C-4bit/C-Q4.gguf" 100
{
    printf 'best\tfam\tauth\tA-4bit\tA (4-bit)\t107\t0\tA.\n'
    printf 'recommended\tfam\tauth\tB-4bit\tB (4-bit)\t2000000107\t0\tB.\n'
    printf 'faster\tfam\tauth\tC-4bit\tC (4-bit)\t100\t0\tC.\n'
} > "$(transform_cache_dir)/curated.tsv"
INTERP_TRANSFORM_CATALOG_TSV="$tcat" interp_eval 'interp_apply_kind transform; interp_cache_stamp' \
    > "$(transform_cache_dir)/curated.stamp"
INTERP_TRANSFORM_CATALOG_TSV="$tcat" \
    /bin/sh "$APP_SCRIPTS/interp.models.load.sh" "$OMC_ACTIONUI_WINDOW_UUID" cached >"$OMCTEST_WORK/loader.log" 2>&1
loader_rc=$?
check "the loader ran cleanly" "0 " "$loader_rc $(/bin/cat "$OMCTEST_WORK/loader.log")"
card_a="$(ui_writes 1102)"
card_b="$(ui_writes 1202)"
card_c="$(ui_writes 1302)"
check "all three cards were painted" "yes" \
    "$([ -n "$card_a" ] && [ -n "$card_b" ] && [ -n "$card_c" ] && echo yes || echo no)"
check "a shared model's card says Installed" "yes" "$(contains "$card_a" '"Installed"')"
check "  and where it is"                     "yes" "$(contains "$card_a" 'A (4-bit) - in the Hugging Face folder, used from there')"
check "  its trash is disabled"               "yes" "$(contains "$card_a" '"disabled": true, "actionID": "interp.models.delete"')"
check "  with the reason"                     "yes" \
    "$(contains "$card_a" 'Shared with other apps in the Hugging Face folder. Delete it from the app that downloaded it.')"
check "  and Download is hidden"              "yes" "$(contains "$card_a" '"actionID": "interp.model.download", "disabled": false, "hidden": true')"
check "without its drafter, Download stays"   "yes" "$(contains "$card_b" '"actionID": "interp.model.download", "disabled": false, "hidden": false')"
check "  and says what it adds"               "yes" \
    "$(contains "$card_b" 'B (4-bit) - in the Hugging Face folder, without its DFlash drafter. Download adds the drafter (2.0 GB).')"
check "Interpreter's own model keeps an enabled trash" "yes" \
    "$(contains "$card_c" '"disabled": false, "actionID": "interp.models.delete"')"
check "the cards are valid JSON" "ok" \
    "$(for c in "$card_a" "$card_b" "$card_c"; do printf '%s' "$c" > "$OMCTEST_WORK/card.txt"; /usr/bin/sed 's/^[^{]*//' "$OMCTEST_WORK/card.txt" > "$OMCTEST_WORK/card.json"; /usr/bin/plutil -convert xml1 -o /dev/null "$OMCTEST_WORK/card.json" >/dev/null 2>&1 || { echo bad; /usr/bin/head -c 120 "$OMCTEST_WORK/card.txt"; echo; }; done; echo ok)"
/bin/rm -rf "$(transform_chooser_marker)"

section "Download fetches only the drafter of a shared model"
# The real worker with a fake Hugging Face (helpers/fake_hf_curl.sh), as test 40 runs it.
reset_document
clear_shared
HF="$OMCTEST_WORK/hf"
/bin/rm -rf "$HF"
/bin/mkdir -p "$HF/auth/Repo/files"
make_bytes "$HF/auth/Repo/files/M-Q4.gguf" 100
make_bytes "$HF/auth/Repo/files/dflash-M.gguf" 7
printf '[{"type":"file","path":"M-Q4.gguf","size":100,"lfs":{"size":100}},{"type":"file","path":"dflash-M.gguf","size":7,"lfs":{"size":7}}]' \
    > "$HF/auth/Repo/tree.json"
wcat="$OMCTEST_WORK/shared.wcatalog.tsv"
printf 'fam%sauth%sM-4bit%s30%s4%sgguf%sRepo/M-Q4.gguf%sRepo/dflash-M.gguf\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" "$tab" > "$wcat"
/bin/mkdir -p "$(transform_cache_dir)" "$(transforms_dir)"
printf 'fam\tauth\tM-4bit\t30\t4\t107\t100\t7\n' > "$(transform_cache_dir)/catalog.tsv"
shared_m="$(hub_file auth Repo M-Q4.gguf 100)"
INTERP_TRANSFORM_CATALOG_TSV="$wcat" interp_eval 'interp_apply_kind transform; interp_find_shared_models'
/bin/cp "$TEST_HELPERS/fake_hf_curl.sh" "$OMCTEST_WORK/hf-curl"
/bin/chmod +x "$OMCTEST_WORK/hf-curl"
INTERP_CURL_TOOL="$OMCTEST_WORK/hf-curl" FAKE_HF_ROOT="$HF" INTERP_TRANSFORM_CATALOG_TSV="$wcat" \
    /bin/sh "$APP_SCRIPTS/interp.download.worker.sh" auth M-4bit transform < /dev/null > /dev/null 2>&1
m="$(transforms_dir)/M-4bit"
check "the download is done"            "done" "$(/bin/cat "$(transform_downloads_dir)/M-4bit/state" 2>/dev/null)"
check "  its total is the drafter's"    "7" "$(/bin/cat "$(transform_downloads_dir)/M-4bit/total" 2>/dev/null)"
check "the drafter is in drafter/"      "7" "$(/usr/bin/stat -f %z "$m/drafter/dflash-M.gguf" 2>/dev/null)"
check "the model was not downloaded"    "0" "$(/usr/bin/grep -c 'M-Q4.gguf$' "$HF/calls.log")"
check "the record is kept"              "yes" "$([ -f "$m/shared-model.txt" ] && echo yes || echo no)"
check "the model is still the shared one" "$shared_m" "$(interp_call gguf_file_in "$m")"
check "  and the drafter Interpreter's"   "$m/drafter/dflash-M.gguf" "$(interp_call gguf_drafter_in "$m")"
check "the folder holds the record and the drafter only" "drafter shared-model.txt" \
    "$(LC_ALL=C /bin/ls "$m" | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"

reset_document
omctest_end
