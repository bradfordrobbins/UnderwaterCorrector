# UnderwaterCorrector — Filtering & Controls

This document describes how images and video frames are corrected in **UnderwaterCorrector**, how the dual Vision-masked pipeline works, and how UI controls map to processing.

---

## Overview

The app corrects underwater photos and video using **Core Image** filters on the GPU. The default path is a **dual pipeline**:

1. **Vision** segments foreground subjects (divers, fish, coral) from open water.
2. **Background** and **foreground** each run a dedicated, predictable filter chain.
3. Results are **composited** with a refined, feathered mask.
4. Optional **post-composite polish** (clarity, sharpen, vignette) may run on the full image.

Exposure fusion, dehazing, and CLAHE are **not** used on the dual-pipeline path. They were removed because they amplified sensor noise in low-contrast water (“purple snow,” “red rust”) and produced unstable results on subjects.

When no subject mask is found (or the mask is empty), dual pipeline still runs — **background pipeline only** on the full frame.

**Dual Pipeline off:** The **entire image** uses the same **background pipeline** as open water (WB, light dehaze, tone, blue/aqua HSL, mild gamma). The old multi-stage legacy chain (EF/CLAHE/global dehaze/smart vibrance) is no longer used in the editor.

---

## Processing flow (dual pipeline)

```mermaid
flowchart TD
    A[Input image .up] --> B[Vision mask generation]
    B --> C{Foreground in mask?}
    C -->|No| D[Background pipeline on full frame]
    C -->|Yes| E[Background + Foreground pipelines]
    E --> F[Composite mask: erode → refine → feather]
    F --> G[CIBlendWithMask]
    D --> H[Optional shared polish]
    G --> H
    H --> I[Output]
```

**Load order (photos):** When dual pipeline is enabled, the editor **generates the mask first**, then applies filters. That keeps the first preview consistent with reset and avoids running legacy full-frame processing before a mask exists.

**Implementation:** `FilterProcessor.processSemanticDualPipeline` in `UnderwaterCorrector/ViewModels/FilterProcessor.swift`.

---

## Subject mask (Vision)

**Source:** `SemanticMaskProvider.swift`

### Generation

Vision analyzes a downscaled copy of the image (max dimension **1536 px**), then scales the mask to full resolution.

| Priority | Source | Typical use |
|----------|--------|-------------|
| 1 | `VNGenerateForegroundInstanceMaskRequest` | Divers, fish, distinct objects |
| 2 | Instance mask buffer (binarized) | When instance list is empty but buffer has data |
| 3 | Underwater color heuristic | Warm/saturated subjects vs blue water |
| 4 | Person segmentation | People |
| 5 | Objectness / attention saliency | Last resort (no bounding boxes) |

The **raw mask** is stored for filtering. A **composite mask** (refine → erode → feather) is used for blending and the green debug overlay.

### Mask refinement (optional)

**Toggle:** Advanced → **Mask Refinement (Water Gaps)** (`FilterOptions.enableSemanticMaskRefinement`, default **on**).

When enabled, a custom kernel carves **lit blue/cyan water pockets** out of the subject mask (arm openings, hose loops, gaps between body and gear). It avoids eroding the outer silhouette so wetsuits stay included.

**Composite mask steps** (order matters):

| Mask Refinement toggle | Steps applied |
|------------------------|---------------|
| **Off** | Align only (raw Vision silhouette, no erosion, pocket carve, or feather) |
| **On** | Align → erode **1.5 px** → blue-water pocket carve → feather **2.0 px** |

Toggling refinement now re-runs the filter (not just the green overlay). With refinement off, open-water gaps between arms may stay on the foreground path; with it on, those pockets route to the background path.

**Debug:** Toolbar mask overlay button shows the composite mask in green.

---

## Background pipeline (open water)

**Sources:** `FilterProcessor.processOpenWaterBackground`, `UnderwaterBackgroundLUT.swift`, `UnderwaterColorCurves.swift`, `UnderwaterDepthCurves.swift`, `SemanticBackgroundPipeline.swift`

Runs on **open-water mask pixels** (dual pipeline on) or the **full frame** (dual pipeline off).

```mermaid
flowchart LR
    A[Input] --> B[33³ Color LUT]
    B --> C[Dehaze]
    C --> D[Tone]
    D --> E[Gamma]
    E --> G[Output]
```

| Step | Code | What it does |
|------|------|--------------|
| 1 | `UnderwaterBackgroundLUT` | **33³ RGB LUT** via `CIColorCubeWithColorSpace` — warm, tint, aqua, blue sat/lum baked in |
| 2 | `UnderwaterDehazePipeline` | Light dehaze when `backgroundDehazeIntensity > 0` |
| 3 | `SemanticBackgroundPipeline.applyTone` | Shadow, highlight protect, contrast only |
| 4 | `CIGammaAdjust` | If `gamma ≠ 100` |

**Replaced:** `CITemperatureAndTint` + separate blue/aqua kernel (too weak for Water Temp/Tint sliders).

---

### UI settings → LUT

| UI control | Effect on LUT |
|------------|----------------|
| **Depth (ft)** | Base `warmStrength`, auto temp/tint anchors, blue sat/lum, dehaze |
| **Water Type** | `UnderwaterProfileCurves` — warm scale, tint bias, aqua mix, sat/lum scale |
| **Water Temp (K)** | Higher K → warmer water (lower K → cooler/bluer), Lightroom-style |
| **Water Tint** | Higher → magenta (less green); lower → green |
| **Blue Saturation** | `backgroundSaturationScale` in LUT water-mask sat |
| **Shadow / Highlight / Contrast** | Post-LUT tone step only |

LUT cubes are **cached** (~24 entries) keyed by depth, profile, temp, tint, blue sat/lum.

**Color space:** `CIColorCubeWithColorSpace` receives `inputColorSpace` from `UnderwaterBackgroundLUT.resolvedColorSpace(for:)` — the `CIImage.colorSpace` of the frame being corrected (Display P3 for most iPhone photos/video, sRGB when embedded). Do not hard-code sRGB on wide-gamut input; that causes fluorescent or clipped blues. Pipeline entry points attach color space explicitly: `UIImage.ciImageForPipeline()`, `FilterProcessor.processImage`, and video `CIImage(cvPixelBuffer:)`.

---

### LUT data sources

1. **`UnderwaterDepthCurves`** — depth formulas for tone, blue sat/lum, dehaze, auto WB anchors  
2. **`UnderwaterProfileCurves`** — per–water-type multipliers (Caribbean, Temperate, Freshwater, Pool)  
3. **`UnderwaterColorCurves.backgroundLUTInputs`** — merges depth + profile + UI temp/tint + slider scales  
4. **`UnderwaterBackgroundLUT.generateCubeData`** — samples `mapPixel()` at 33³ RGB lattice  

---

### LUT input math (`UnderwaterColorCurves`)

**Water Type** sets per-profile anchors (`UnderwaterProfileCurves.lutAnchor`): auto temp/tint, blue sat/lum curves, dehaze gate, and LUT scales.

**Water Temp / Tint** drive the LUT **absolutely** (not tiny deltas from auto):

```
uiWarm  = ((whiteBalanceTemp - 100) / 100) × 0.58 × profile.warmLUTScale
uiTint  = -((whiteBalanceTint - 100) / 100) × 0.62 × profile.tintLUTScale
depthWarm = min(0.32, 0.06 + depthOffset × 0.0026) × profile.warmLUTScale
warmStrength = clamp(depthWarm + uiWarm, 0.04, 0.92)
tintBias = clamp(uiTint, -0.55, 0.55)
```

`blueSaturation` / `blueLuminance` come from depth + profile anchors (Background column sliders).

Display Kelvin (Lightroom-style): `6500 + ((wbTemp - 100) / 100) × 3000` — **lower K = cooler/bluer**, **higher K = warmer**. Slider **3500–9000 K**; tint **+ = magenta**, **− = green**.

---

### Per-pixel LUT mapping (`mapPixel`)

For each RGB cube cell \([0,1]^3\):

**Global (all pixels):**

```
R += warm × (0.14 - R×0.10);  G += warm × (0.07 - G×0.04);  B -= warm × B×0.18
R += tint×(-0.10);  G += tint×0.14;  B += tint×(-0.06)
```

**Water mask** `w` (blue/cyan dominance, same as former kernel):

```
w = max(smoothstep(B-max(R,G)), smoothstep(G-R on cyan) × 0.9)
```

**On water pixels:**

- Chroma × `blueSaturation`, luminance × `blueLuminance`  
- Aqua: boost G, trim R, restore B (strength from `aquaGreenMix`)

---

### Depth curves (tone + dehaze, post-LUT)

```
shadow         = min(0.25, 0.05 + depthOffset × 0.0020)
highlight      = min(0.65, 0.38 + depthOffset × 0.0015)
contrast       = min(1.08, max(0.95, contrast_depth / 100))
blueSaturation = max(0.85, 1.0 - depthOffset × 0.0015)
blueLuminance  = min(1.25, 1.05 + max(0, depth-10) × 0.0030)
dehazePercent  = min(6, max(0, (depth-50) × 0.08))
```

---

### Water Type anchors (`UnderwaterProfileCurves.lutAnchor`)

Each profile changes auto **temp/tint**, **blue sat/lum** curves, **dehaze** timing, and LUT strength. Example at **40 ft**:

| Profile | Auto temp (internal) | Blue sat | Blue lum | LUT warm scale |
|---------|----------------------|----------|----------|----------------|
| Caribbean Warm | ~115 | ~0.98 | ~1.15 | 1.0 |
| Temperate Sea | ~124 | ~0.94 | ~1.19 | 1.18 |
| Freshwater | ~109 | ~1.00 | ~1.12 | 0.88 |
| Pool | ~104 | ~1.05 | ~1.22 | 0.68 |

---

### Data flow (simple mode)

```
Depth + Water Type → syncFromDepthCurve() → sliders
toFilterParameters() → processOpenWaterBackground()
  → UnderwaterBackgroundLUT.apply (CIColorCubeWithColorSpace)
  → dehaze → applyTone → gamma
```

---

## Foreground pipeline (subjects)

**Source:** `SemanticForegroundPipeline.swift`

Subjects get a **direct-drive** chain: matrix math and standard adjustment filters only (fast, stable, no LAB fusion).

| Step | Filter | Behavior |
|------|--------|----------|
| 1 | `CIColorMatrix` | Red `1.0 + depth_ft × 0.028`; green/blue attenuate with depth (subjects stay warm, not cyan) |
| 2 | `CIHighlightShadowAdjust` | Shadow lift from UI; highlight protect from UI |
| 3 | `CIColorControls` | Contrast from UI; saturation slider splits warm matrix (step 1) + mild uniform sat (avoids cyan pump) |
| 4 | `CIUnsharpMask` | radius **2.0**, intensity from UI |

Dual pipeline **does not** run depth-aware aggressive correction, RGB multipliers, or smart vibrance on subjects — keeps water tools off foreground pixels.

**Shadow lift** replaces exposure fusion for lifting dark crevices on coral and gear without washing highlights.

---

## Compositing

`CIBlendWithMask`:

- **Mask = white** → foreground (subject) path  
- **Mask = black** → background (open water) path  

Because the mask is feathered (~2 px), sharp subject detail blends into smooth water without hard halos.

---

## Post-composite polish (optional)

After blending, **shared polish** may run on the **full** image if enabled in simple or Advanced UI:

- Clarity (local contrast via unsharp-style processing)
- Sharpen
- Vignette

Defaults keep these **off** to avoid edge halos. Subject sharpening is already applied in the foreground pipeline.

---

## Simple controls (left rail)

Mapped via `SimpleFilterSettings` → `FilterParameters` / `FilterOptions`.

### Scene

| Control | Range | Effect |
|---------|-------|--------|
| **Depth (ft)** | 10–150 (default **40**) | Split curves: water WB + background dehaze/blue HSL + foreground red matrix & tone |
| **Water Type** | Caribbean Warm, Temperate Sea, Freshwater, Pool | LUT profile modifiers + auto WB anchors |

Changing depth or water type calls `syncFromDepthCurve()` (see **Depth → sliders** below).

### Background column

Used for **all pixels** when dual pipeline is **off**, and for **open water only** when dual is **on**.

| Control | Range | Depth auto (via `backgroundToneFromDepth`) |
|---------|-------|---------------------------------------------|
| **Shadow Lift** | 0–0.4 | ~7% at 20 ft → ~11% at 40 ft → caps at 25% (counters contrast darkening) |
| **Highlight** | 0–0.8 | Rises with depth (protect bright water / limit wash-out) |
| **Contrast** | 0.95–1.15 | ~1.02 at 20 ft → ~1.05 at 40 ft (floor 0.95 for airy shallows) |
| **Blue Saturation** | 0.80–1.10 | Blue/cyan chroma; auto eases toward **0.85** at depth (airier, less dense) |

### Open Water (top of rail)

| Control | Range | Effect |
|---------|-------|--------|
| **Water Temp** | 3500–9000 K | LUT warmth — **higher K = warmer** water, **lower K = cooler/bluer** |
| **Water Tint** | −80 … +80 | LUT tint — **+ = magenta** (reduce green cast), **− = green** |

**Water Temp / Tint:** Drive the **background LUT**. Matches Lightroom-style slider direction (not the old inverted Kelvin mapping).

### Foreground column (dual pipeline **on** only)

| Control | Range | Default | Effect |
|---------|-------|---------|--------|
| **Shadow Lift** | 0–0.6 | 0.28 | `CIHighlightShadowAdjust.shadowAmount` on foreground |
| **Highlight** | 0–0.8 | 0.50 | Highlight protect: `highlightAmount = 1.0 − (value × 0.5)` |

### Optional polish

| Control | Effect |
|---------|--------|
| **Enable clarity / sharpen / vignette** | Master toggle for post-composite polish |
| Clarity, Sharpen, Vignette, Vignette Radius | Applied after dual-pipeline blend |

---

## Advanced panel (right rail)

### Semantic Pipeline

| Toggle | Default | Effect |
|--------|---------|--------|
| **Dual Pipeline (Vision Mask)** | On | Mask split: background + foreground paths; **off** → full frame background pipeline |
| **Mask Refinement (Water Gaps)** | On | Carve water pockets from mask before composite |

### Debugging (legacy single-pipeline only)

These step toggles apply **only when Dual Pipeline is off**. With dual pipeline on (default), correction uses the fixed background + foreground Core Image paths; toggling dehaze, EF, or CLAHE here has no effect.

The Advanced **Filter Parameters** sliders (depth, dehaze %, EF %, etc.) still sync to `FilterParameters`, but simple mode zeros dehaze/EF/CLAHE strengths — legacy steps also require non-zero slider values to run.

**Optional polish** (simple rail) maps to post-composite clarity/sharpen/vignette and works in both modes when enabled.

---

## Open-water fallback (dual pipeline on)

If Vision finds **no foreground** (nil mask, empty mask, or `noForegroundFound`):

- Processing runs **`processOpenWaterOnly`** — background pipeline on the **entire** image.
- **Legacy** EF/CLAHE/dehaze is **not** applied.

This prevents empty blue-water shots from triggering “purple snow” legacy processing.

**Legacy fallback** applies only when the user disables **Dual Pipeline (Vision Mask)** in Advanced.

---

## Parameter mapping reference

| UI / `FilterParameters` | Dual pipeline usage |
|-------------------------|---------------------|
| `depth` | Foreground color matrix (red up, blue down with depth); background WB curve |
| `whiteBalanceTemp` / `whiteBalanceTint` | Background white balance (via Kelvin + tint sliders) |
| `shadowAmount` | Foreground shadow lift |
| `highlightAmount` | Foreground highlight protect |
| `contrast` | Foreground contrast (`contrast / 100`, clamped 1.0–1.5) |
| `backgroundDehazeIntensity` | Depth-scaled open-water dehaze (0–6% cap, after 50 ft) |
| `backgroundBlueLuminanceScale` | Depth-scaled blue/cyan luminance (no UI slider yet) |
| `dehazingIntensity` | Forced **0** in simple mode (legacy full-frame dehaze) |
| `exposureFusionStrength` | Forced **0** in simple mode |
| `claheStrength` | Forced **0** in simple mode |
| `openWaterClarityEnabled` | Forced **off** in simple mode |
| `clarity`, `sharpening`, `vignette*` | Post-composite polish only |

---

## Key source files

| File | Role |
|------|------|
| `ViewModels/FilterProcessor.swift` | Orchestration, legacy pipeline, compositing, polish |
| `Processing/SemanticMaskProvider.swift` | Vision masks, refinement, composite mask |
| `Processing/UnderwaterBackgroundLUT.swift` | 33³ background color LUT generate + apply |
| `Processing/UnderwaterColorCurves.swift` | LUT inputs from depth + profile + UI |
| `Processing/SemanticBackgroundPipeline.swift` | Post-LUT tone (shadow/contrast) |
| `Processing/UnderwaterDepthCurves.swift` | Depth curves, profile modifiers, dehaze |
| `Processing/SemanticMaskTemporalSmoother.swift` | Video mask EMA between keyframes |
| `Processing/SemanticForegroundPipeline.swift` | Subject direct-drive chain |
| `Models/FilterParameters.swift` | Depth curves, validation |
| `Models/FilterOptions.swift` | Feature toggles |
| `Views/SimpleControlsView.swift` | Simple control layout |
| `Views/ControlPanelView.swift` | Advanced / semantic toggles |
| `Views/EditorView.swift` | Mask-before-filter load order, overlay |

---

## Design rationale (short)

| Avoid on open water | Why |
|---------------------|-----|
| CLAHE | Hunts contrast in uniform blue → noise |
| Heavy dehaze / global dehaze | Crushes blacks, color shifts on uniform water |
| Exposure fusion | Lifts shadows globally → milky water |

| Use on subjects | Why |
|-----------------|-----|
| Depth-based red matrix | Predictable compensation for red attenuation |
| Shadow lift | Targeted lift without global EF |
| Mask isolation | Subject edits do not corrupt background water |

---

## Video notes

**Preview (editor):**

- Vision runs on **keyframes** every **0.5 s** of timeline position (scrub or playback), not every frame.
- Between keyframes the last mask is reused; new keyframes are blended with an **EMA** (`SemanticMaskTemporalSmoother`, α ≈ **0.35**) to reduce edge pulsing.
- Filter + composite still run per displayed frame (GPU Core Image only on those frames).

**Export (`VideoProcessor`):**

- Export does not yet pass semantic masks; frames use the **legacy** `runPipelineStages` path unless extended later.

**Thermal / performance:** Per-frame `VNGenerateForegroundInstanceMaskRequest` at 30–60 fps would stress the Neural Engine. Keyframing limits Vision to ~2 runs/second during continuous playback; scrubbing jumps may trigger extra keyframes when the timeline moves ≥ 0.5 s.

---

## Depth → sliders (`syncFromDepthCurve`)

When depth or water type changes, `SimpleFilterSettings.syncFromDepthCurve()` updates **two curves** via `UnderwaterDepthCurves`:

| Target | Source |
|--------|--------|
| Water temp / tint | `UnderwaterDepthCurves.backgroundWhiteBalance` |
| Background shadow, highlight, contrast, blue saturation | `UnderwaterDepthCurves.background` |
| Background dehaze %, blue luminance | Same curve → `backgroundDehazeIntensity` / `backgroundBlueLuminanceScale` in `toFilterParameters()` |
| Foreground shadow, highlight, contrast, saturation | `UnderwaterDepthCurves.foreground` |

Manual tweaks to column sliders are kept until the user moves **Depth** or **Water Type** again.

---

## Future work

- **Mask refinement** — Improve pocket-carve kernel (arm gaps, hoses), erosion strength, and feather so refinement off/on is predictable on busy scenes; tune subject vs water color heuristics in `refineSubjectMask`.
