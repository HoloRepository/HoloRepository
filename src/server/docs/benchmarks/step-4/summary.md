# Step 4: equivalence

358 scans, 358 ran, failures: none

## Voxel agreement with the reference raw maps (pass: ≥ 99.9% on every scan)

| Label choice | Scans | Mean % | Worst % (scan) | Below 99.9% |
|---|---|---|---|---|
| nvidia | 357 | 99.9808 | 99.1511 (kits23_case_00564) | 15: kits23_case_00564, amos_0273, amos_0351, amos_0320, amos_0358, amos_0279, amos_0403, amos_0207, amos_0287, amos_0237 |
| original | 357 | 99.9989 | 99.9967 (amos_0350) | 0 |
| nvidia off ties | 357 | 99.9984 | 99.9953 (amos_0350) | 0 |

nvidia is judged off ties: CT voxels halfway between two 1.5 mm voxels (nearest neighbour has two equally right answers there; SimpleITK rounds up, the reference's Invertd followed float noise). `original` interpolates scores, so it has no ties.

## amos: mean Dice / NSD over 300 scans (raw maps, before clean-up)

| Map | Dice | NSD |
|---|---|---|
| ours_nvidia | 0.8597 | 0.8612 |
| ref_nvidia | 0.8597 | 0.8613 |
| ours_original | 0.8672 | 0.8591 |
| ref_original | 0.8672 | 0.8591 |

Ours − reference, nvidia: -0.00002 Dice (pass: within 0.001) → pass

Ours − reference, original: +0.00000 Dice (pass: within 0.001) → pass

Gain original − nvidia (ours): +0.0075 Dice (95% CI +0.0071 to +0.0079); demo +0.0074 (+0.0070 to +0.0078) → inside

## kits23: mean Dice / NSD over 29 scans (raw maps, before clean-up)

| Map | Dice | NSD |
|---|---|---|
| ours_nvidia | 0.5229 | 0.4501 |
| ref_nvidia | 0.5230 | 0.4502 |
| ours_original | 0.5236 | 0.4476 |
| ref_original | 0.5236 | 0.4476 |

Ours − reference, nvidia: -0.00007 Dice (pass: within 0.001) → pass

Ours − reference, original: +0.00000 Dice (pass: within 0.001) → pass

Gain original − nvidia (ours): +0.0006 Dice (95% CI -0.0008 to +0.0020)

## msd: not scored

Its expert labels are specialist structures (add-ons, step 6).

## Time and memory (scans that ran)

| | Median | 90th pct | Max |
|---|---|---|---|
| Total s | 7.05 | 10.75 | 32.54 |
| ct load s | 0.85 | 1.63 | 2.30 |
| inference s | 3.97 | 6.05 | 25.68 |
| mapping back nvidia s | 0.30 | 0.42 | 1.07 |
| mapping back original s | 1.35 | 2.16 | 10.75 |
| preprocessing s | 0.14 | 0.21 | 0.61 |
| Peak device GB | 11.92 | 14.27 | 19.04 |
| Peak RAM GB (process) | 2.15 | 2.51 | 8.65 |
