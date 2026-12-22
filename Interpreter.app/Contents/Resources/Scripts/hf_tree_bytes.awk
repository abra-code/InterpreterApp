# hf_tree_bytes.awk - the bytes of a Hugging Face tree API answer, read as `plutil -p` prints it:
# every file in it, or only the files named in `want` (tab-separated), and 0 when a named
# file is not in it (all of them or nothing: a card must not promise a download that then fails).
#   /usr/bin/plutil -p <tree.json> | /usr/bin/awk -v want="<path><TAB><path>" -f hf_tree_bytes.awk
#
# Per-object accumulate-then-flush (same pattern as the download worker's enumeration): plutil
# prints keys ALPHABETICALLY, so an LFS object's nested lfs."size" precedes its "path" - a
# match-as-you-stream filter would miss every LFS file. Each object's first "size" is its real
# size (an LFS object repeats it nested), and the object is decided at its boundary. Only "file"
# objects count: a directory whose path matched a name would otherwise satisfy the filter.

BEGIN {
    count = split(want, names, "\t")
    for (i = 1; i <= count; i++) {
        if (names[i] != "" && !(names[i] in wanted)) { wanted[names[i]] = 1; nwant++ }
    }
}

function flush() {
    if (!started || type != "file") return
    if (nwant == 0) { total += size; return }
    if ((path in wanted) && !(path in seen)) { total += size; seen[path] = 1; found++ }
}

/^[[:space:]]*[0-9]+ => \{/ { flush(); started = 1; size = 0; counted = 0; path = ""; type = "" }
/"path" =>/ { v = $0; sub(/.*"path" => "/, "", v); sub(/".*/, "", v); path = v }
/"type" =>/ { v = $0; sub(/.*"type" => "/, "", v); sub(/".*/, "", v); type = v }
/"size" =>/ { if (!counted) { n = $3; gsub(/[^0-9]/, "", n); size = n; counted = 1 } }

END { flush(); print (found < nwant) ? 0 : total + 0 }
