# curate_by_family.awk - the TEXT TRANSFORM model chooser's curation: per family, a Best Quality,
# a Recommended and a Faster card (transform families do different jobs, so each family keeps
# its own cards). Moved unchanged from lib.interp.models.sh; the rules are documented above
# interp_curate_models there.
#   /usr/bin/awk -F'\t' -v ram=<hw.memsize bytes> -f curate_by_family.awk <catalog cache>
# Output: "section <TAB> row <TAB> heavy" per card on stdout (best, recommended, faster), ROW
# records on stderr.

function peak(sz) { return sz*1.15 + 1500000000 }
{ fam[NR]=$1; auth[NR]=$2; name[NR]=$3; par[NR]=$4; bits[NR]=$5; size[NR]=$6; N=NR
  if (!($1 in famseen)) { famseen[$1]=1; forder[++nfam]=$1 } }
END {
    offer_ceil = ram*0.92; comfy_ceil = ram*0.55; heavy_floor = ram*0.70
    nout = 0
    for (f=1; f<=nfam; f++) {
        fname = forder[f]
        cnt = 0
        for (i=1; i<=N; i++) if (fam[i]==fname && peak(size[i]) <= offer_ceil) { cnt++; fit[cnt]=i }
        if (cnt==0) continue
        # Recommended = the highest-quality COMFORTABLE variant at bits <= 6 (catalog
        # order is the quality ranking, so first match wins). 6-bit is eligible because
        # the quant bake-offs showed it quality-indistinguishable from 8-bit at ~3/4 the
        # size; 8-bit stays Best-only so the two sections keep distinct meanings.
        # PARAMS FLOOR, ratio-bounded: dropping ONE params class below the second-best
        # offerable is fine - that is the Recommended slot doing its job as the fast
        # daily driver (a 27B is really much slower than a 12B; user-confirmed) - but
        # collapsing further (12B -> 4B is 3x fewer params) loses too much quality, so
        # a drop past 2.5x clamps back to the second-best offerable even though it sits
        # slightly over the comfort line. 2.5 divides the catalog class ratios (2.25 for
        # 27->12, 3+ for 12->4 and 7->1.8).
        rec = 0
        for (k=1; k<=cnt; k++) { i=fit[k]; if (bits[i]+0 <= 6 && peak(size[i]) <= comfy_ceil) { rec=i; break } }
        if (rec != 0 && cnt >= 2 && par[fit[2]] + 0 > 2.5 * (par[rec] + 0)) rec = fit[2]
        if (rec==0) rec = (cnt>=2 ? fit[2] : fit[1])
        best = (fit[1]!=rec ? fit[1] : 0)
        # Faster gets its speed from FEWER PARAMS, not fewer bits: within the
        # smallest-params offerable class take the first (= highest-quant, by catalog
        # order) variant that is still comfortable, falling back to the class smallest
        # only when nothing in it is comfortable.
        minpar = par[fit[1]] + 0
        for (k=2; k<=cnt; k++) if (par[fit[k]] + 0 < minpar) minpar = par[fit[k]] + 0
        fast = 0; fclass = 0
        for (k=1; k<=cnt; k++) { i=fit[k]; if (par[i] + 0 == minpar) { fclass=i; if (fast==0 && peak(size[i]) <= comfy_ceil) fast=i } }
        if (fast==0) fast = fclass
        if (fast==rec || fast==best) fast = 0
        if (best) { nout++; osec[nout]="best"; oidx[nout]=best }
        nout++; osec[nout]="recommended"; oidx[nout]=rec
        if (fast) { nout++; osec[nout]="faster"; oidx[nout]=fast }
    }
    if (nout==0) exit 1
    ns = split("best recommended faster", secs, " ")
    for (s=1; s<=ns; s++)
        for (o=1; o<=nout; o++)
            if (osec[o]==secs[s]) {
                i = oidx[o]
                print secs[s] "\t" i "\t" ((peak(size[i]) > heavy_floor) ? 1 : 0)
            }
    for (i=1; i<=N; i++) print "ROW\t" i "\t" fam[i] "\t" auth[i] "\t" name[i] "\t" par[i] "\t" bits[i] "\t" size[i] > "/dev/stderr"
}
