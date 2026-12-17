# UnderwaterCorrector — Filtering & Controls

This document describes how images and video frames are corrected in **UnderwaterCorrector**, how the Vision-masked dual pipeline works, and how UI controls map to processing.

---

## Overview

The app corrects underwater photos and video with **Core Image** on the GPU, in a **linear-light** working space. One correction runs for every frame:

1. **Shared adaptive white balance** — hue is decided once, for the whole frame, from the image itself (plus a depth prior).
2. **Chroma denoise** proportional to the gain just applied.
3. **Background path** (open water): veil removal → tone → blue/aqua HSL.
4. **Foreground path** (subjects, only when Vision found one): red reconstruction → tone → vibrance → sharpen.
5. **Composite** with a wide feathered mask → gamma → optional polish.

The two paths differ in **tone and detail only**. Because hue is shared, a mask error shows up as a soft tonal transition rather than a colour halo at the seam.

Exposure fusion, CLAHE and the legacy global dehaze are **not** used in the editor. The former 33³ background LUT (additive warm/tint offsets) and the depth-only foreground red multiply were removed: offsets lifted blacks to brown and yellowed whites, and an uncapped `1 + depth × 0.028` red gain clipped skin and amplified red noise regardless of scene content.

**Dual Pipeline off** (Advanced): no subject mask is used; the whole frame takes the background path after the shared WB.

**Implementation:** `FilterProcessor.processUnified` in `UnderwaterCorrector/ViewModels/FilterProcessor.swift`.

---

## Processing flow

```mermaid
flowchart TD
    A[Input image .up, linear working space] --> B[Vision subject mask]
    A --> C[Shared adaptive white balance]
    B -.subject weight.-> C
    C --> D[Chroma denoise ∝ gain]
    D --> E[Background: veil removal → tone → blue/aqua HSL]
    D --> F{Subject mask?}
    F -->|Yes| G[Foreground: red reconstruction → tone → vibrance → sharpen]
    F -->|No| H[Result = background]
    E --> I[CIBlendWithMask, feather ≈ 0.5% of long edge]
    G --> I
    I --> J[Gamma]
    H --> J
    J --> L[Look grade: red mix → hue-selective saturation → S-curve]
    L --> M[Optional polish]
    M --> K[Output]
```

---

## 1. Shared adaptive white balance

**Source:** `Processing/AdaptiveWhiteBalance.swift`, `Processing/SceneStatistics.swift`

### Estimate

- **Statistic:** shades-of-gray (Minkowski p = 6) over a 256 px analysis copy, in linear light.
- **Weights:** subject-mask pixels 1.0; blue-dominant open water 0.35; pixels below ≈ sRGB 20 or above ≈ 90% luma excluded. Water is blue by nature, so letting it dominate would push the water to grey; subjects (sand, skin, gear, rock) carry the neutral evidence.
- **Measured gains:** `(1/e_r)^β, 1, (1/e_b)^β` with β = 0.8 — a deliberate trace of the ambient cast so open water stays blue.
- **Depth prior:** `r = 1 + offset × 0.020 × profileScale` (cap 3.0), `b = 1 − offset × 0.0035 × profileScale` (floor 0.5).
- **Already-balanced guard:** if the measured R/B ratio is ≥ ~0.9 (strobe, pool, very shallow) the prior fades to 1. A strobe-lit subject at 30 m no longer gets pushed orange.
- **Blend:** log-space mix of measured and prior by the **Auto White Balance** slider (0 = prior only, 1 = measured only, default 0.75).
- **User Temp / Tint:** multiplicative gains on top — `r × (1 + 0.45 t)`, `b × (1 − 0.45 t)` for temp; `g × (1 − 0.30 m)`, `r,b × (1 + 0.15 m)` for tint.
- **Clamps:** R ≤ 3.0, B ∈ [0.5, 1.5], G ≤ 1.6.

### Apply

Per-channel multiply (von Kries) in linear light with:

- **Shadow pin:** gains fade to 1 below luma 0.008 so the noise floor stays neutral.
- **Soft knee:** above 0.82 per channel, `k + (1−k)·u/(1+u)` rolls into 1.0 instead of clipping.

Black stays black; neutral stays neutral; nothing is added, only scaled.

Debug (`FilterOptions.debugGPU`): logs illuminant, measured, prior, balanced-confidence and final gains per run.

---

## 2. Chroma denoise

**Source:** `Processing/ChromaDenoise.swift`

Luma from the original, chroma from a Gaussian-blurred copy (radius ≈ 0.15% of long edge). Strength `= min(0.85, (maxGain − 1) / 1.5)` — nothing at 1×, full at ~2.5×. Removes the coloured speckle that red gain exposes without softening detail.

---

## 3. Background path (open water)

**Source:** `Processing/SemanticBackgroundPipeline.swift`, `Processing/VeilRemoval.swift`, `Processing/DisplayGammaTone.swift`

| Step | What |
|------|------|
| Veil removal | `J = (I − h·A) / (1 − h)` in linear light. `A` = weighted mean of lit, blue/cyan, non-subject pixels; `h` = **Veil Removal %** / 100 (cap 0.30). Water-coloured pixels are unchanged; darker objects gain contrast against the veil. Replaces the old per-pixel `min(R,G)` "dehaze", which was a tone curve, not a transmission estimate. |
| Shadow / highlight | `CIHighlightShadowAdjust`, radius 0 (per-pixel curve, no halos) |
| Contrast | `CIColorControls` wrapped in linear→sRGB→linear so it pivots on display mid-grey rather than 73% brightness |
| Blue/aqua HSL | Chroma × **Blue Saturation**, luminance × depth-curve `blueLuminance`, on blue/cyan pixels only |

---

## 4. Foreground path (subjects)

**Source:** `Processing/SemanticForegroundPipeline.swift`, `Processing/RedChannelReconstruction.swift`

| Step | What |
|------|------|
| Red reconstruction | Ancuti 2018: `R' = R + α (Ḡ − R̄)(1 − R) G`, and the same for blue in green water. Ḡ, R̄ are measured over the subject region after the shared WB. Self-limits through `(1 − R)`, vanishes when the region is already balanced, shadow-pinned. α = **Red Recovery** slider (default 1.0). |
| Shadow / highlight | Foreground column sliders |
| Contrast | Display-gamma contrast (Foreground column) |
| Vibrance | `CIVibrance` amount `(saturation − 1) × 1.2` — lifts muted colour, leaves already-vivid colour |
| Sharpen | `CIUnsharpMask`, radius ≈ 0.1% of long edge, intensity from slider |

---

## 5. Composite

`CIBlendWithMask` with mask white = foreground. The composite mask is built by `SemanticMaskProvider.compositeMask`:

| Mask Refinement toggle | Steps |
|------------------------|-------|
| **On** (default) | erode ≈ 0.1% of long edge → carve lit water pockets → feather |
| **Off** | feather only |

Feather radius is **≈ 0.5% of the long edge** (10 px at 2048), always applied. With hue shared between the two paths a wide tonal blend is safe and hides Vision's boundary error.

---

## 6. Look grade

`UnderwaterLook.apply` runs on the corrected composite, in **display gamma** (wrapped in linear → sRGB → linear), and is what the commercial "underwater LUTs" do on top of a white-balanced image, written out as three strength-scaled operations instead of a baked 3D table. One slider, **Look Strength** `s` (0–1, default 0.6); `s = 0` is an exact identity.

| Step | Operation | At `s = 1` |
|------|-----------|-----------|
| Red mix | `R' = R + m·(G − B)` — neutral-preserving cross-channel term. Yellow/green-leaning pixels (skin, sand, coral that lost red) regain red; blue-leaning pixels (water) lose a little and read as deeper blue. This is the hue split a per-channel gain cannot do. | `m = 0.45` |
| Hue-selective saturation | Saturation about luma, gain `1 + (base + warm·W + water·Wt)·vibrance·gates`. `W` is a window around 20° (±35…75°), `Wt` around 200° (±30…60°). `vibrance = 1 − 0.6·sat` protects already-saturated colour; luma gate drops near-black / near-white; a chroma gate (`sat` 0.04→0.14) keeps near-neutrals (grey sharks, wetsuits) out of the hue boosts. | base 0.08, warm 0.55, water 0.22 |
| S-curve | Luma blended toward `smoothstep(x)`, chroma preserved by scaling RGB. 0 → 0 and 1 → 1 exactly. | blend 0.40 (mid-grey slope ≈ 1.2) |

Why a separate stage: the correction is tuned conservative on purpose (partial gain, water weight, clamps) so open water stays blue and masks don't halo. That leaves images accurate but flat next to a LUT. The look restores the punch without touching the illuminant decision, so it cannot reintroduce the old LUT's black-point and white-point drift.

---

## Subject mask (Vision)

**Source:** `Processing/SemanticMaskProvider.swift`

Vision analyses a copy ≤ **1536 px**, then the mask is scaled to full resolution.

| Priority | Source | Notes |
|----------|--------|-------|
| 1 | `VNGenerateForegroundInstanceMaskRequest` | Divers, fish, distinct objects |
| 2 | Instance mask buffer (binarised) | When the instance list is empty but the buffer has data |
| 3 | Person segmentation | Trained model; tried before the heuristic |
| 4 | Underwater colour heuristic | Warmth + saturation score → Otsu → morphology. **Accepted only if** the region's mean score exceeds the rest of the frame by ≥ 0.10 — Otsu always finds a split, and on an empty reef that split used to become a random "subject". |
| 5 | Objectness / attention saliency | Last resort |

`maskContainsForeground` reads coverage as linear floats (≥ 0.5% of the frame).

**Video (editor preview):** Vision runs on keyframes every **0.5 s**; between keyframes the last mask is reused and new keyframes are EMA-blended (`SemanticMaskTemporalSmoother`, α ≈ 0.35).

**Video (export):** `VideoProcessor` now runs the same keyframe + EMA scheme during export and passes the mask to `processCIImageForVideo`, so exported video matches the preview. Previously export silently dropped the subject path.

---

## Simple controls (left rail)

`SimpleFilterSettings` → `FilterParameters`. **No tolerance snapping:** the editor no longer calls `withDepthCalculation()` on the way to the processor, which used to create ±5-unit dead zones in Water Temp, Tint and Foreground Contrast.

### Scene

| Control | Range | Effect |
|---------|-------|--------|
| **Depth (ft)** | 10–150 | WB prior, veil default, tone-curve defaults |
| **Water Type** | Caribbean Warm, Temperate Sea, Freshwater, Pool | Prior strength, blue sat/lum curves, veil defaults |
| **Water Temp** | 3500–9000 K | Multiplicative R/B gain on the shared WB; higher = warmer |
| **Water Tint** | −80 … +80 | Multiplicative G vs R/B gain; + = magenta |
| **Auto White Balance** | 0–1 | 0 = depth prior only, 1 = measured only |

Changing depth or water type calls `syncFromDepthCurve()`, which resets the column sliders and the veil default and returns Water Temp / Tint to neutral — they are manual trims on top of the adaptive WB, which already carries the depth prior.

### Background column

| Control | Range | Depth default |
|---------|-------|---------------|
| **Veil Removal %** | 0–30 | 0 until the profile's `dehazeStart`, then slope × depth (Caribbean: 0 at 25 ft, 12 cap) |
| **Shadow Lift** | 0–0.4 | ~0.11 at 40 ft |
| **Highlight** | 0–0.8 | ~0.43 at 40 ft |
| **Contrast** | 0.95–1.15 | ~1.05 at 40 ft |
| **Blue Saturation** | 0.80–1.10 | eases toward 0.85 at depth |

### Foreground column (needs a subject mask)

| Control | Range | Default |
|---------|-------|---------|
| **Red Recovery** | 0–2 | 1.0 |
| **Shadow Lift** | 0–0.6 | ~0.28 |
| **Highlight** | 0–0.8 | ~0.50 |
| **Contrast** | 100–155 | ~105 |
| **Saturation** | 1.0–1.5 | ~1.13 (vibrance) |
| **Sharpen** | 0–1 | 0.5 |

### Look

| Control | Range | Default |
|---------|-------|---------|
| **Look Strength** | 0–1 | 0.6 — correction only ← → warm pop, richer water, S-curve |

---

## Advanced panel (right rail)

| Toggle | Default | Effect |
|--------|---------|--------|
| **Dual Pipeline (Vision Mask)** | On | Off → no subject mask; whole frame takes the background path |
| **Mask Refinement** | On | Erode + water-pocket carve before feathering |

The legacy step toggles (dehaze, EF, CLAHE, depth-aware, RGB multipliers …) only affect `runPipelineStages`, which the editor no longer calls.

---

## Regression grid

`scripts/regression_grid.sh [output_dir] [simulator]` renders every image in `RegressionImages/` through the editor path (normalise → Vision mask → `processImage`) at 40 ft / 15 ft / 80 ft plus the mask overlay, and writes `<name>_grid.png` and `contact_sheet.png`. See `RegressionImages/README.md` for the scene set to collect.

`UnderwaterCorrectorTests/PipelineBehaviourTests.swift` pins the invariants with synthetic frames: kernels compile, black stays black, a blue cast is reduced (not re-tinted), a neutral frame at 100 ft is left alone, the simple sliders round-trip without dead zones, and the look stage is an identity at 0, keeps greys/black/white fixed at 1, warms warm hues and deepens water.

---

## Key source files

| File | Role |
|------|------|
| `ViewModels/FilterProcessor.swift` | `processUnified` orchestration, compositing, polish (legacy chain retained but unused) |
| `Processing/AdaptiveWhiteBalance.swift` | Illuminant estimate, prior, user gains, apply kernel |
| `Processing/SceneStatistics.swift` | Weighted mean / p-norm readback |
| `Processing/ChromaDenoise.swift` | Chroma-only smoothing |
| `Processing/VeilRemoval.swift` | Veiling-light estimate and subtraction |
| `Processing/DisplayGammaTone.swift` | Display-gamma contrast, shadow/highlight |
| `Processing/RedChannelReconstruction.swift` | Ancuti red/blue compensation |
| `Processing/SemanticBackgroundPipeline.swift` | Background tone + blue/aqua HSL |
| `Processing/SemanticForegroundPipeline.swift` | Subject chain |
| `Processing/UnderwaterLook.swift` | Post-correction look grade (red mix, hue-selective saturation, S-curve) |
| `Processing/SemanticMaskProvider.swift` | Vision masks, fallback order, acceptance test, composite mask |
| `Processing/UnderwaterDepthCurves.swift` | Depth / profile curves (tone, blue HSL, veil default) |
| `Models/FilterParameters.swift`, `Models/SimpleFilterSettings.swift` | Parameters and simple-UI mapping |
| `ViewModels/VideoProcessor.swift` | Export with keyframed masks |

---

## Design rationale (short)

| Decision | Why |
|----------|-----|
| One WB for the whole frame | Hue seams at the mask edge are the most visible artefact; tone seams are not |
| Multiplicative gains, not offsets | Offsets lift blacks and tint whites; gains preserve both |
| Measured + prior, not depth alone | Distance to subject, strobes and water type matter more than depth |
| Red reconstruction, not red multiply | Rebuilds from green instead of scaling noise; self-limiting |
| Chroma-only denoise | Gain exposes chroma noise; luma detail must survive |
| Contrast in display gamma | Linear-space pivot darkens dark frames |
| Veil subtraction | Models the actual degradation; per-pixel `min(R,G)` did not |
| Wide feather | Cheapest way to hide Vision's boundary error once hue is shared |
