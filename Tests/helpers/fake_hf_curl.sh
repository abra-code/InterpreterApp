#!/bin/sh
# helpers/fake_hf_curl.sh - a curl that answers the download worker's two kinds of Hugging Face
# request from a folder instead of the network, so the worker can be run whole.
#
#   $FAKE_HF_ROOT/<author>/<repo>/tree.json      the tree API answer for that repo
#   $FAKE_HF_ROOT/<author>/<repo>/files/<path>   the file served for resolve/main/<path>
#
# Every URL asked for is appended to $FAKE_HF_ROOT/calls.log. A file or repo the folder does not
# hold answers as curl -f does for a 404: exit 22, nothing written.

root="${FAKE_HF_ROOT:?fake_hf_curl.sh needs FAKE_HF_ROOT}"
out=""
url=""
take_out=0
for arg in "$@"; do
    if [ "$take_out" = 1 ]; then
        out="$arg"
        take_out=0
        continue
    fi
    case "$arg" in
        -o) take_out=1 ;;
        https://*) url="$arg" ;;
    esac
done
printf '%s\n' "$url" >> "$root/calls.log"

case "$url" in
    https://huggingface.co/api/models/*/tree/main*)
        repo="${url#https://huggingface.co/api/models/}"
        repo="${repo%%/tree/main*}"
        [ -f "$root/$repo/tree.json" ] || exit 22
        /bin/cat "$root/$repo/tree.json"
        exit 0 ;;
    https://huggingface.co/*/resolve/main/*)
        rest="${url#https://huggingface.co/}"
        repo="${rest%%/resolve/main/*}"
        path="${rest#*/resolve/main/}"
        [ -f "$root/$repo/files/$path" ] || exit 22
        [ -n "$out" ] || exit 2
        /bin/cp "$root/$repo/files/$path" "$out"
        exit $? ;;
esac
exit 22
