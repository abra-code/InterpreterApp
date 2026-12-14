# interp.tmodels.init - fired when the Text Transform model chooser loads. Binds this window to the
# transform library, which ALSO records the window's kind for every later handler: the shared init
# below creates the chooser marker dir under the transform downloads dir, and the library resolves
# a chooser window's kind from where that dir lives. Then retitles the window's header.

source "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.interp.sh"

interp_apply_kind transform

"$dialog" "$window_uuid" 900 "Text Transform Models"
"$dialog" "$window_uuid" 901 "Download a model to rewrite text on your Mac. These choices are picked for your Mac's memory; the Recommended section is the best balance of quality and speed."
# The window's own section headings are the translation chooser's (one best and one fast pick
# across families); transform families do different jobs, so this chooser keeps per-family
# Best Quality / Recommended / Faster sections (curate_by_family.awk).
"$dialog" "$window_uuid" 1101 "Best Quality"
"$dialog" "$window_uuid" 1103 "Highest quality, but slower and more memory-demanding. A heavy model uses most of this Mac's memory, so other apps may slow down while it runs."
"$dialog" "$window_uuid" 1201 "Recommended"
"$dialog" "$window_uuid" 1203 "Near-top quality and much faster than the largest models - the best balance of accuracy and speed for everyday use."
"$dialog" "$window_uuid" 1301 "Faster"
"$dialog" "$window_uuid" 1303 "Fewest parameters, so they run quickest. Handle everyday text well, but can miss nuance the larger models catch."

# The shared chooser init, running on the transform bindings applied above.
source "$SCRIPTS_DIR/interp.models.init.sh"
