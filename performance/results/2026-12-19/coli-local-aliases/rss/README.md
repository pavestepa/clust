# Why compiler RSS varied on the IR smoke check

19 December 2026 · macOS 26.6.2 arm64 · Apple M3 target · [Reproduction and metric definitions](../../../../coli-local-aliases/rss/README.md) · [Original comparison](../README.md)

**The earlier +17.19% paired increase did not reproduce.** Across 12 fresh pairs the median change was **+0.17%**. The baseline executable alone spanned 204 MiB. The candidate spanned 156 MiB. This input provides no evidence of a comparable persistent increase from the alias proof. Smaller differences are still possible.

## Unmodified release builds

Both CLIs checked the same staged `compiler/ir_smoke.cl` overlay with `--release --overflow-checks=on` and default PURO. They reported the P8-rounded, P9, P10 and P11 bootstrap optimizations. Both inherited `MallocNanoZone=0`. The old compiler is `151c450`. The candidate includes the sequential local alias change. Its Mach-O `__TEXT` segment is 16 KiB larger.

| Metric, MiB | Old median | Candidate median | Paired change | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Peak RSS | 1,208.2 | 1,229.7 | +0.17% | −4.78% to +5.26% |
| Maximum observed lifetime physical footprint | 983.8 | 955.1 | −3.94% | −13.63% to +4.65% |

Each change is the median of twelve within-pair ratios. Dividing the two column medians gives a different statistic. [All 24 processes](release.csv) and [paired estimates](summary.json) are separate from the [original six pairs](../README.md#compilation-and-memory). The first pair overlapped preliminary diagnostic work. Excluding it gives −0.52% RSS with a 95% interval of −8.11% to +5.11%. Alternating which compiler ran first gave a second-versus-first estimate of +3.29% with an interval of −0.53% to +9.41%. The data do not establish an order effect.

On the same candidate binary, pair 6 reached 1,098.8 MiB RSS and 1,059.2 MiB maximum footprint. Pair 11 reached 1,254.9 MiB RSS and only 834.2 MiB maximum footprint. RSS and the memory charged to the process by macOS can move in opposite directions. The observer's largest sampled RSS was within 3.4 MiB of the kernel high-water mark in every run.

## What moves inside RSS

Eight [standalone diagnostic runs](residency.csv) sampled the same allocation positions. The usable capacity of live allocations peaked at **940.52 MiB** every time. The table compares two runs of the **same old executable** at request 54,788,096, the sample closest to entry into final validation.

| Counter, MiB | Run 4 | Run 6 |
| --- | ---: | ---: |
| Usable bytes of live buffers | 699.14 | 699.14 |
| Allocator bytes in use, including other clients | 699.15 | 699.15 |
| Internal resident pages | 921.73 | 680.42 |
| Reusable pages | 14.42 | 535.56 |
| Compressed pages | 69.84 | 0.00 |
| Current RSS | 939.00 | 1,218.83 |
| Peak RSS over the whole run | 1,194.12 | 1,224.38 |

At this point the second run had 521.14 MiB more reusable pages and 241.31 MiB fewer internal resident pages. Together those two counter differences account for the 279.83 MiB change in current RSS. Compressed bytes are reported separately. Adding them to RSS would count a different quantity. A reusable page is an OS accounting category. It gives no direct measure of bytes that the compiler could eliminate.

The peak difference between those two runs was only 30.26 MiB. In the first run the high-water mark was reached earlier. At shutdown all eight drivers had freed every tracked buffer, yet the task still reported between 886 and 1,181 MiB reusable. Process RSS alone obscures both when data was needed and when the driver let it go.

### Independent pilot

An exploratory pass also reproduced a 168 MiB **peak** swing on a single old executable. It ran the standalone frontend in old, new, new, old order with `check <overlay>` and no CLI flags. Its sampler also collected fault counters. These four runs are separate from the release statistics and the eight flagged diagnostic runs. At request 34,078,720 every run held 928.44 MiB of usable buffers.

| Pilot | Current RSS, MiB | Reusable, MiB | Internal, MiB | Whole-run peak RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| Old 1 | 1,006.94 | 4.14 | 999.98 | 1,050.69 |
| New 1 | 1,185.98 | 398.44 | 784.75 | 1,186.75 |
| New 2 | 1,183.14 | 397.52 | 782.83 | 1,210.77 |
| Old 2 | 1,187.34 | 397.12 | 787.41 | 1,218.78 |

The observations support differences in page residency and the timing of reclamation as the main explanation for the earlier signal. The original six pairs have no VM time series, so their individual peaks cannot be reconstructed. These measurements do not identify the system event that triggered any particular reclamation.

## What occupies the live peak

The standalone drivers produced the [same allocation event digest](summary.json) across **64,930,564 allocation or resize requests and 60,391,547 non-null frees**. The digest includes the prior request ID of each resized or freed buffer. Both requested 74,599,497,633 bytes cumulatively, peaked at **909,261,790 bytes (867.14 MiB)** at request 33,094,055, and returned to zero. The candidate entered the sequential alias proof zero times.

The [stage measurements](phases.csv) place the payload peak in the first provisional result inference window of [body feedback](../../../../../compiler/src/check/bodies.cl). The driver stages [final validation](../../../../../compiler/src/coli/validation.cl) later, at request 54,753,205. This command runs the checker without LLVM emission.

| Window of last allocation or resize | Bytes still live at the peak, MiB |
| --- | ---: |
| Startup through first body check | 186.07 |
| First repeated body pass | 176.22 |
| Temporary MIR graph construction in `learn_views` | 354.52 |
| Provisional return analysis | 150.33 |
| Total | 867.14 |

### A bounded optimization target

The [return analysis](../../../../../compiler/src/coli/returns.cl) keeps a `State.slots` vector per visited block. At a join, `visit` builds a merged vector by iterating over all slots. Both old and new builds use the [rounded P8 reservation](../../../../../compiler/bootstrap/specialize.py) for this loop. It rounds the physical request to a power of two while preserving the logical capacity.

At the payload peak, the site counters found **4,125 live merge buffers totalling 135,168,000 bytes (128.91 MiB)**. The 43 copies made on first visits totalled 897,496 bytes, and the active working copy occupied 20,872 bytes. These three sites account for **129.78 MiB of the 150.33 MiB** added during provisional return inference. They are already included in the table above.

The working copy and mean first-visit copy both indicate 2,609 eight-byte slots. The mean physical request for a merged vector was 32,768 bytes, enough for 4,096 slots. At that width the rounding difference across 4,125 buffers is about **46.8 MiB** of requested payload. This is a sizing estimate for one instant. The allocator may still round requests, the peak may move, and a tighter reservation can change compilation time.

### Exact reservation control

A [private diagnostic build](exact-control.csv) changed only the physical request in this one merge loop to the exact bound times eight. It passed the same smoke check. The allocation and free counts, stage request positions, payload peak request and zero final balance were preserved. The digest changed with the request sizes, as expected.

| Metric | Rounded | Exact | Difference |
| --- | ---: | ---: | ---: |
| Peak requested payload | 867.14 MiB | 820.34 MiB | −46.80 MiB (−5.40%) |
| Peak usable bytes from the allocator | 940.52 MiB | 908.30 MiB | −32.23 MiB (−3.43%) |
| Cumulative requests | 69.48 GiB | 55.00 GiB | −14.48 GiB (−20.84%) |
| Single marked process peak RSS | 1,211.92 MiB | 1,241.91 MiB | +29.98 MiB |

The [control](summary.json) confirms a reduction in live buffer sizes. Cumulative bytes include repeated requests over time. One marked process per configuration cannot establish an RSS or speed change. The observed RSS increase is within the run-to-run spread above. The next step is a paired release benchmark across large inputs, including compilation time, physical footprint, RSS, output equivalence and failure paths. The current production compiler retains rounded P8, the existing COLI rules and default PURO.
