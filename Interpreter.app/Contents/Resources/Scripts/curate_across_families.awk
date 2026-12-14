# curate_across_families.awk - the TRANSLATION model chooser's curation: the best model for this
# Mac's memory, a fast one, and one card per other model size that fits.
#   /usr/bin/awk -F'\t' -v ram=<hw.memsize bytes> -f curate_across_families.awk <catalog cache>
#
# Input: the cached catalog, one row per variant (family, author, repo, params, bits,
# size_bytes), in GLOBAL QUALITY ORDER, best first, across every family: models.catalog.tsv is
# ordered by measured translation quality (blind-judged spikes), not by family.
# params is the total in billions ("7", "1.8") or, for a mixture-of-experts model,
# "<total>A<active>" ("30A3": 30B weights, 3B active per token). Speed follows the ACTIVE
# parameters, so a 30B-A3B outruns a dense 7B.
#
# Output on stdout, one line per card, sections in display order:
#   section <TAB> row <TAB> heavy(1/0)      section in {best, fast, other}
# and on stderr one "ROW <TAB> row <TAB> family <TAB> author <TAB> repo <TAB> params <TAB> bits
# <TAB> size" record per input row, which the shell joins to the cards (interp_curate_models).
#
# Memory model (all against hw.memsize R): estimated peak = weights * 1.15 + 1.5 GB (short-context
# KV cache, activations, runtime). RUNS WELL if peak <= 75% R: the load manager's budget
# (MEMORY_BUDGET_PERCENT in lib.interp.load.sh), so a pick that runs well never makes Interpreter
# unload other windows' models just to hold it, and it stays under the GPU working-set limit macOS
# sets (about two thirds of memory on small Macs, more on large ones). OFFERED if peak <= 92% R
# (it will load, with little room left); a card above 75% is marked Heavy.
#
#   best  = the first row (best quality) that runs well; if none does, the first offered row.
#   fast  = among rows that run well, the smallest ACTIVE-parameter class, its best-quality row;
#           omitted when that is the best pick itself (on the smallest Macs).
#   other = one card per family and total size not already shown, in quality order: the class's
#           best row that runs well, else its best offered row (Heavy).

function peak(sz) { return sz * 1.15 + 1500000000 }
function total(p) { return p + 0 }
function active(p,   k) { k = index(p, "A"); return k ? substr(p, k + 1) + 0 : p + 0 }

{ fam[NR] = $1; auth[NR] = $2; name[NR] = $3; par[NR] = $4; bits[NR] = $5; size[NR] = $6; N = NR }

END {
    good_ceil = ram * 0.75; offer_ceil = ram * 0.92

    best = 0
    for (i = 1; i <= N; i++) if (peak(size[i]) <= good_ceil) { best = i; break }
    if (!best) for (i = 1; i <= N; i++) if (peak(size[i]) <= offer_ceil) { best = i; break }
    if (!best) exit 1

    minact = -1
    for (i = 1; i <= N; i++)
        if (peak(size[i]) <= good_ceil && (minact < 0 || active(par[i]) < minact)) minact = active(par[i])
    fast = 0
    if (minact >= 0)
        for (i = 1; i <= N; i++) if (peak(size[i]) <= good_ceil && active(par[i]) == minact) { fast = i; break }
    if (fast == best) fast = 0

    print "best\t" best "\t" ((peak(size[best]) > good_ceil) ? 1 : 0)
    if (fast) print "fast\t" fast "\t0"

    shown[fam[best] SUBSEP total(par[best])] = 1
    if (fast) shown[fam[fast] SUBSEP total(par[fast])] = 1
    for (i = 1; i <= N; i++) {
        c = fam[i] SUBSEP total(par[i])
        if (c in shown) continue
        pick = 0
        for (j = i; j <= N; j++)
            if (fam[j] SUBSEP total(par[j]) == c && peak(size[j]) <= good_ceil) { pick = j; break }
        if (!pick)
            for (j = i; j <= N; j++)
                if (fam[j] SUBSEP total(par[j]) == c && peak(size[j]) <= offer_ceil) { pick = j; break }
        shown[c] = 1
        if (pick) print "other\t" pick "\t" ((peak(size[pick]) > good_ceil) ? 1 : 0)
    }

    for (i = 1; i <= N; i++)
        print "ROW\t" i "\t" fam[i] "\t" auth[i] "\t" name[i] "\t" par[i] "\t" bits[i] "\t" size[i] > "/dev/stderr"
}
