# interp.models.info - a card's (i) button in the model chooser. Presents a window-modal sheet
# (ModelInfoSheet.json via omc_present_modal) with the model's name, per-family guidance, its
# HuggingFace download source, where it installs locally, creator credit, and the license
# notice as MARKDOWN - clickable source/license links, which the old omc_present_alert (plain
# strings only) could not render. The Gemma families share the mandatory Gemma terms links
# (the full text ships in NOTICE.txt beside the downloaded weights); Hy-MT3 and Hy-MT2 are Apache 2.0.
# The sheet's content Text (id 4010) is populated right after presentation - modal views are
# registered in the window's pool ON present, so the set can target them immediately.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.sh"
source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.models.sh"

case "$OMC_ACTIONUI_TRIGGER_VIEW_ID" in ''|*[!0-9]*) exit 0 ;; esac
[ "$OMC_ACTIONUI_TRIGGER_VIEW_ID" -gt 2000 ] 2>/dev/null || exit 0
row=$(interp_card_row_of_id "$OMC_ACTIONUI_TRIGGER_VIEW_ID")

[ -f "$CACHE_DIR/curated.tsv" ] || exit 0
tab=$(/usr/bin/printf '\t')
line=$(curated_row "$CACHE_DIR/curated.tsv" "$row")
[ -n "$line" ] || exit 0
sec=""; fam=""; author=""; repo=""; label=""; size=""; heavy=""; desc=""
IFS="$tab" read -r sec fam author repo label size heavy desc <<EOF
$line
EOF
[ -n "$repo" ] || exit 0

case "$fam" in
    milmmt) credit="Created by Xiaomi (MiLMMT-46, built on Google Gemma 3)."; build="MLX build" ;;
    hymt3)  credit="Created by Tencent (Hy-MT3)."; build="GGUF build (runs on the bundled llama.cpp)" ;;
    hymt)   credit="Created by Tencent (Hy-MT2)."; build="GGUF build (runs on the bundled llama.cpp)" ;;
    humanizer|gohumanize)
            credit="Created by $author ($(family_display_name "$fam"))."; build="GGUF build (runs on the bundled llama.cpp)" ;;
    gemma4it)
            credit="Created by Google (Gemma 4 12B instruct)."; build="GGUF build (runs on the bundled llama.cpp)" ;;
    museglimmer)
            credit="Created by Meta (Muse Glimmer 1.5 30B), with its DFlash drafter."; build="GGUF build by Unsloth (runs on the bundled llama.cpp)" ;;
    *)      credit="Created by Google (TranslateGemma, built on Gemma 3)."; build="MLX build" ;;
esac
case "$fam" in
    hymt3|hymt|humanizer|gohumanize|gemma4it|museglimmer) license="**License:** distributed under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0)." ;;
    *)    license="**License:** provided under and subject to the [Gemma Terms of Use](https://ai.google.dev/gemma/terms). Use is also subject to the [Gemma Prohibited Use Policy](https://ai.google.dev/gemma/prohibited_use_policy)." ;;
esac

# A gguf row's real repo comes from the catalog's gguf_file column ("repo/file.gguf" form);
# the curated repo column is then only the local install name. A retired model's row is in
# models.retired.tsv instead (translation only: interp_retired_tsv prints nothing for text
# transform).
hf_name="$repo"
retired_list="$(interp_retired_tsv)"
gf=$(/usr/bin/awk -F"$tab" -v a="$author" -v n="$repo" \
    '/^[[:space:]]*#/ { next } $2==a && $3==n && $6=="gguf" { print $7; exit }' \
    "$INTERP_CATALOG_TSV" ${retired_list:+"$retired_list"})
case "$gf" in */*) hf_name="${gf%%/*}" ;; esac
url="https://huggingface.co/$author/$hf_name"

dest="$MODELS_DIR/$repo"
shared="$(shared_model_path "$dest")"
if [ -n "$shared" ]; then
    loc="**Found in $(shared_source_phrase "$dest"):** $shared

Interpreter uses it from there and never deletes it, because other apps use it too."
    case "$(model_install_state "$author" "$repo")" in
        shared-no-drafter) loc="$loc Its DFlash drafter is not beside it; Download adds the drafter to Interpreter's own folder." ;;
    esac
elif model_installed_at "$dest"; then
    loc="**Installed at:** $dest"
else
    loc="**Will download to:** $dest (about $(bytes_to_gb "$size"))"
fi

md="### $label

$(family_blurb "$fam")

**Source:** [$author/$hf_name]($url)

$loc

$credit $build from the Hugging Face repository above.

$license"

"$dialog" "$window_uuid" omc_window omc_present_modal "ModelInfoSheet"
"$dialog" "$window_uuid" 4010 markdown "$md"

exit 0
