# FMXPaint

An original object-and-mask image editor written in Object Pascal, with a
FireMonkey (FMX) user interface. Its workflow follows the late-90s object
editors (objects as layers, masks, an effects gallery with live preview,
unlimited undo, web output), extended with what a modern editor needs:
16 bits per channel, ICC colour management, layer groups and masks,
adjustment layers, healing tools, macros, and a wide set of file formats
implemented natively in Pascal.

The engine (`src/`) has no UI dependencies and builds with both
**Free Pascal 3.2** (`{$MODE DELPHI}`) and **Delphi**. The application
(`app/`) is an FMX program built with Delphi for **Windows (Win32 / Win64)**.

## Features

### Editing
- **Objects (layers)** with opacity, fill opacity (the Fill slider: fades
  the pixels but not the layer effects), visibility, lock, thumbnails, drag
  to reorder, merge down and flatten.
- **Advanced blending** (Layer Effects > Blending Options): knockout
  (shallow / deep), Blend Clipped Layers as Group, Blend Interior Effects
  as Group and Transparency Shapes Layer, drawn as Photoshop does; macro
  commands `object.fill-opacity` and `object.blending`.
- **Layer groups**: nested, collapsible, with their own opacity and blend
  mode (Pass Through by default). Object > Group (Ctrl+G) / Ungroup
  (Ctrl+Shift+G).
- **Layer masks**: reveal / hide all or from the selection, paint on the
  mask, invert, reset, disable (Shift-click), view alone (Alt-click), link,
  apply, delete, load as selection; Density and Feather (Object > Layer
  Mask > Mask Properties, or `object.mask-set density= feather=`). Every mask operation is a recordable
  command (`object.mask-*`, with an optional `index=` to target any
  object) on layers, groups and adjustment layers.
- **Vector masks and shapes** (PSD): vector masks on layers and groups are
  applied with density, feather and invert; shape and fill layers are drawn
  from their path, fill (solid, gradient, pattern) and stroke when the file
  has no pixels for them; layer-effect strokes on shapes follow the path.
- **Clipping masks**: Object > Create Clipping Mask (Ctrl+Alt+G), or
  Alt-click the line between two rows. Ctrl- and Shift-click select several
  rows to group them at once.
- **Blend modes**: the full Photoshop set in Photoshop's order (Normal,
  Dissolve, Darken, Multiply, Colour Burn, Linear Burn, Darker Colour,
  Lighten, Screen, Colour Dodge, Linear Dodge, Lighter Colour, Overlay,
  Soft Light, Hard Light, Vivid Light, Linear Light, Pin Light, Hard Mix,
  Difference, Exclusion, Subtract, Divide, Hue, Saturation, Colour,
  Luminosity), at 8 and 16 bits.
- **Adjustment layers** (non-destructive): Levels, Curves, Brightness/
  Contrast, Hue/Saturation, Colour Balance, Invert, Threshold, Posterize,
  Gradient Map, Channel Mixer, Photo Filter, Exposure, Black & White,
  Selective Colour, Vibrance, Colour Lookup (`.cube` / `.3dl` or a
  device-link profile), and a Filter layer that runs any effect live.
  Curves use Photoshop's curve shape (a natural spline, which can overshoot
  between close points); Brightness / Contrast has Photoshop's legacy
  formula (exact, the default) and its modern one (approximated).
  Hue / Saturation has Colorize and the six colour ranges (Reds … Magentas)
  with draggable range sliders, using Photoshop's formula. Gradient Map has
  any number of colour stops with midpoints, smoothness, Classic /
  Perceptual / Linear / Smooth, reverse, dither and noise gradients, with a
  gradient editor. Exposure in 32-bit PSD files works in linear light.
  Effects > Adjust > Shadows / Highlights has Photoshop's ten settings, as
  an effect or a Filter layer.
- **Layer effects** (Object > Layer Effects, or right-click a row): drop and
  inner shadow, outer and inner glow, bevel and emboss, satin, colour /
  gradient / pattern overlay and stroke, with copy / paste between objects.
  Contours (with presets), bevel textures and gradients with middle stops
  are editable.
- **Shape layers**: Object > Shape Properties edits a shape's fill (colour,
  gradient, pattern) and stroke (width, inside / centre / outside, caps,
  joins, dashes, opacity, colour / gradient / pattern) with live preview;
  the Rectangle, Ellipse and Polygon tools can draw shape layers. Shapes
  stay editable vector shape layers in PSD files.
- **Smart objects**: Object > Smart Object keeps the original image and a
  list of smart filters you can toggle, reorder, edit and mask; convert to
  pixels at any time. 45 Photoshop smart filters are redrawn, among them the
  Distort filters, Lens Blur, Surface Blur, Smart Sharpen, Reduce Noise and
  adjustments used as filters; smart filter masks and warped smart objects
  from PSD files are drawn. Painting on a smart object offers Convert to
  Pixels or Paint on New Layer Above.
- **Editable text**: text stays live. Click it with the Text tool, or
  double-click it with the Object Picker, to retype it; fonts, size, bold /
  italic / underline, colour, alignment, tracking and leading can be set
  per run of characters, with kerning (Metrics / Optical / manual). Text
  stays live when scaled, rotated, skewed or flipped, and through Image
  Size, Canvas Size and crop. Object > Text > Warp Text has Photoshop's 15
  warp styles and warped text stays editable. Hebrew and Arabic follow the
  Unicode bidirectional algorithm, Arabic letters are joined, and Indic and
  Thai text is shaped by the system.
- **Masks / selections**: rectangle (with Fixed Ratio and Fixed Size),
  ellipse, lasso, polygon, magic wand, colour range, feather, grow, shrink,
  saved mask channels. Selections drawn with the tools are recorded in
  macros and replay exactly.
- **Painting**: brush, airbrush, pencil, eraser, clone, smudge, blur /
  sharpen, dodge / burn, sponge, tint, colour replace, fill, gradients,
  shapes; brush presets panel.
- **Retouching**: Healing Brush and Spot Healing Brush (Poisson blending),
  Edit > Content-Aware Fill (PatchMatch, recordable in macros), and a source
  circle for the clone and healing tools.
- **Effects**: 55+ effects with a live-preview gallery; tone tools (Levels,
  Curves, Auto Enhance); warps (perspective, free distort, mesh, lens
  correction, straighten); decorative frames.
- **Transforms**: object scale / rotate / flip with handles, image size,
  canvas size, crop.
- **Unlimited undo / redo** with a history panel and a memory cap.

### Precision and colour
- **16 bits per channel**: Image > Bit Depth. 16-bit PNG, TIFF and PSD,
  32-bit float TIFF / PSD and 10/12-bit AVIF open without being reduced.
  Effects, transforms, painting, healing, tone tools, layer compositing,
  `.8bf` plug-ins that support 16 bits and batch processing work at 16
  bits; files save back at 16 bits (AVIF at 10 or 12). Large layered images
  are composited on all cores, visible area first.
- **Working space for compositing**: Image > Mode > Working Space (RGB, Lab
  or CMYK, optionally with a CMYK profile) sets the colour space in which
  blend modes, semi-transparent pixels and Pass Through groups mix, as
  Photoshop does for Lab and CMYK files. Pixels stay RGB. Lab and CMYK PSDs
  open in their own space.
- **Text gamma**: the "Blend Text Colours Using Gamma" setting Photoshop
  doesn't save in the file can be set per document (Image > Mode > Text
  Gamma).
- **ICC colour management** (pure Pascal engine, checked against
  LittleCMS): embedded profiles are read and written for PNG, JPEG, TIFF,
  WebP, AVIF, PSD, GIF and `.fxp`; Image > Colour Profile > Assign /
  Convert; a working space; display conversion through the profile of the
  monitor the window is on.
- **CMYK**: CMYK and YCCK JPEGs (decoded in Pascal, bit-exact with
  libjpeg), CMYK TIFF, CMYK PSD and CMYK images in PDFs are converted
  through their embedded profile, or a built-in generic CMYK profile.
  CMYK PSDs keep each layer's original inks while its pixels are unchanged
  (moving keeps them, editing drops them): the document is blended from
  those inks and converted to RGB once, and unchanged layers save back
  exactly.

### Workflow
- **Rulers, guides and grid** with snapping; units px, in, cm, mm, pt, pica.
- **Macros**: record, edit and play back actions (Macro menu); every
  command is recordable and macros can be run by **batch processing**
  over folders of images. Adjustment layers are commands too
  (`adjust.add`, `adjust.set`, and the read-only `adjust.get`), with one
  JSON settings format per type (documented in `src/ImgAdjustCmd.pas`);
  the agent panel can use them to read and change adjustment layers.
- **Scanner and camera import**: File > Acquire through WIA and TWAIN,
  multi-page feeders, and import from cameras and phones.
- **Photoshop filter plug-ins** (`.8bf`), 32- and 64-bit, from configurable
  plug-in folders.
- **Animation**: frame-per-object animation with timing and GIF / WebP
  export.
- **Web output**: image maps and slicing.
- **Printing** with layout and preview; **image browser** with thumbnails.

### AI models (Effects > AI)
- **Replicate** (cloud, needs your own API token, stored encrypted with
  Windows DPAPI): Remove Background (fast / high quality), Upscale
  (crystal-upscaler), Enhance & Upscale (clarity-pro-upscaler), Restore
  Faces, Colourise, Depth Map, Generative Fill (sends the selection as the
  mask), Edit with a Prompt. The run dialog shows the output size and the
  estimated price; a notice explains that images are uploaded.
- **Run Any Replicate Model…** builds a settings form from the model's
  published input schema; results can be saved as presets. Presets live in
  an editable JSON file.
- **Local (offline, free)**: background removal with U2-Net, IS-Net or
  BiRefNet-lite through ONNX Runtime (`onnxruntime.dll`, 64-bit build);
  results match rembg. AI Settings explains where to get the runtime and
  can download the models.
- Background removal adds a **layer mask**, so the original pixels are kept
  and the edge can be refined with a brush. Every run is one undo step and
  is recordable (`ai.run`), so batch can process a folder.

### Agent panel (View > Agent)
- Type what you want ("brighten the midtones and add a soft vignette") and
  a language model does it with FMXPaint's own commands. Every macro
  command, plug-in commands included, is offered to the model as a tool,
  next to read-only tools that describe the image, its objects and the
  selection. Each command the agent runs is one undo step and records into
  a macro; **Undo agent changes** reverts the whole last request.
- Deleting, merging, flattening, resizing or cropping the image, mode and
  bit-depth changes, file export and paid AI models (with the price
  estimate) ask you first; a refusal is passed back to the model.
- The model is reached through your **PasClaw gateway** (`pasclaw gateway`,
  OpenAI-compatible `POST /v1/responses` with client tools), never a model
  vendor directly. Agent Settings: gateway URL (default
  `http://127.0.0.1:8088`), gateway token (sent as `Authorization: Bearer`,
  stored encrypted with DPAPI; `PASCLAW_GATEWAY_TOKEN` wins), model (blank =
  the gateway's default) and the step limit (default 20 requests per message).
- The gateway's route passes text only, so the agent works from the
  document's structure (sizes, names, bounds), not from the pixels.

## File formats

All codecs marked *native* are implemented in Object Pascal in `src/`.

| Format | Open | Save | Notes |
|---|---|---|---|
| FMXPaint `.fxp` | yes | yes | native; keeps objects, groups, masks, adjustment layers, guides, ICC profile, 16-bit data |
| PSD / PSB | yes | yes | native; layers, groups, layer and clipping masks, blend modes, adjustment layers; RGB, grey, indexed, CMYK, Lab, bitmap, duotone, multichannel; 8/16/32-bit; layer effects; editable text layers; smart objects with smart filters; unchanged text and smart objects keep Photoshop's data on save |
| PNG | yes | yes | native; 1–16 bits, ICC / sRGB / gAMA / cHRM |
| JPEG | yes | yes | system codec; CMYK / YCCK through the native decoder |
| TIFF | yes | yes | native; multi-page, LZW / Deflate / PackBits, 8/16/32-bit float, CMYK |
| WebP | yes | yes | native; lossy and lossless, alpha, animation |
| AVIF | yes | yes | native AV1 decoder and encoder (multi-threaded); 8/10/12-bit |
| HEIC / HEIF | yes | – | through the operating system's codec (Windows) |
| Camera RAW, JPEG XL | yes | – | through the operating system's codecs where installed |
| GIF | yes | yes | native; animation, large-file streaming, high-colour GIFs |
| PDF | yes | yes | native; page picker, encrypted / damaged files; export one page per object or frame |
| SVG / SVGZ | yes | yes | native rasteriser at a chosen DPI: gradients, patterns, markers, text on a path, filters; export as images per object |
| BMP, ICO, CUR, TGA, PCX, PPM / PGM / PBM | yes | yes | native |
| QOI, DDS, XPM, XBM, SGI, Sun Raster, WBMP, Farbfeld | yes | yes | native |

## Repository layout
- `src/` – the engine (FPC and Delphi). Main units:
  - `ImgCore` rasters, objects, documents, compositing; `ImgBlend` blend
    maths; `ImgLayers` groups, layer and clipping masks
  - `ImgUndo` undo / redo; `ImgMacro` macro engine; `ImgBatch` batch
  - `ImgFilters`, `ImgTone`, `ImgWarp`, `ImgTransform`, `ImgFrames` effects
    and transforms; `ImgAdjust` / `ImgAdjustMore` adjustment layers;
    `ImgLayerFx` layer effects; `ImgSmartObj` smart objects and smart
    filters; `ImgTextLayer` editable text
  - `ImgPaint`, `ImgBrushPresets`, `ImgHeal` painting and retouching;
    `ImgMask`, `ImgChannels` selections
  - `ImgHiBit`, `ImgHiFx`, `ImgHiPaint`, `ImgHiHeal`, `ImgLayersHi`,
    `ImgHiPar` 16 bits per channel
  - `ImgIcc`, `ImgIccIO`, `ImgCmyk`, `ImgDisplayProfile` colour management;
    `ImgWorkSpace*` Lab / CMYK compositing
  - `ImgGuides` rulers, guides, grid, snapping
  - formats: `ImgFile` (`.fxp`, BMP, TGA, PCX, PNM), `ImgPng`, `ImgTiff`,
    `ImgPsd` / `ImgPsdLayers` / `ImgPsdDesc` / `ImgPsdText` /
    `ImgEngineData` / `ImgLayerFxPsd`, `ImgGif`, `ImgWebP*`, `ImgAvif` / `ImgAv1*` /
    `ImgHeif*`, `ImgJpegDec` / `ImgJpegEnc` / `ImgJpegCmyk`, `ImgPdf*`,
    `ImgSvg*`, `ImgIco`, `ImgFormatsExtra`
  - `ImgAcquire`, `ImgTwain`, `ImgWia`, `ImgDib` scanner and camera import
  - `ImgAi`, `ImgAiReplicate`, `ImgOnnx`, `ImgJson` AI models (presets in
    `ImgAiPresets.json`); `ImgAgent` the agent (commands as model tools)
- `app/` – the FMX application (Delphi). Forms are built in code (no `.fmx`
  files). Feature units register their menu commands and panels through
  `FPPlugins` and talk to the application only through `TFPHost`.
- `tests/` – console test suites (FPC; several also build with Delphi).
  Some suites compare against reference tools (LittleCMS, libjpeg-turbo,
  libavif, psd-tools, resvg / rsvg-convert, qpdf, poppler) through helper
  Python scripts when those are installed, and skip those sections
  otherwise.
- `harness/` – stand-alone test hosts (8bf host, AVIF checks, scanner fakes).

## Building

**Application**: open `app/FMXPaint.dproj` in RAD Studio and build Win32
or Win64 (Release).

**Engine tests** (Free Pascal):
```bash
mkdir -p build && fpc -Mdelphi -O2 -Fusrc -Fisrc -Futests -Fitests -FUbuild -FEbuild tests/TestFilters.dpr && build/TestFilters
```
Each `tests/Test*.dpr` builds the same way.

## Known limitations
- **16-bit**: `.8bf` plug-ins that only support 8 bits run at 8 bits (the
  status bar says so). Batch saves 16 bits only to PNG, TIFF, PSD and
  `.fxp`; other formats are saved at 8 bits, with a note in the results.
  A clipping base whose effects use the clipping group's composite and is
  a Pass Through group or has knockout layers around is drawn on one
  thread; every other document, with or without effects, is drawn on all
  cores at 8 and 16 bits.
- **Working space**: in Lab, the modes Photoshop doesn't offer there
  (Darken, Lighten, Dodge, Burn, Difference, Exclusion, Subtract, Divide,
  Darker / Lighter Colour) mix in RGB; in Lab and CMYK, Dissolve and
  layer effects mix in RGB. Lab blend modes are not yet checked against
  Photoshop files. Lab images, and CMYK images with edited layers, composite
  more slowly than RGB ones (16-bit Lab most).
- **PSD**:
  - Layer effects: bevel and emboss, satin, inner shadows and glows,
    contours, noise, Precise glows, spread and rotated, scaled patterns are
    drawn approximately. Overlays on shapes follow the pixels' edges rather
    than the path. Painting on a shape turns it into plain pixels; fill
    layers without a path can't get a stroke. Shape
    strokes: dash start and direction, and strokes about 1 px wide, differ
    slightly from Photoshop. Fill layers without pixels in CMYK or Lab
    16-bit files aren't drawn; gradient fills in greyscale files and soft
    edges in 32-bit files are approximate.
  - Blending: fill opacity in the special modes (Colour / Linear Burn and
    Dodge, Vivid / Linear Light, Difference) is exact, except on layers with
    effects over transparency or with Transparency Shapes off, where the
    fill isn't drawn; Hard Mix with fill, fill on Pass Through groups and
    32-bit files (Photoshop blends in
    linear light) are approximate.
  - Masks: density and feather on a shape layer's own vector path aren't
    drawn; adjustment layers can't have density or feather; View Mask Alone
    shows the mask without them.
  - Smart filters: Camera Raw, Liquify, Shake Reduction, Vanishing Point,
    Lens Correction, Adaptive Wide Angle and other unmapped filters keep
    Photoshop's pixels (the reason is listed on open). Lens Blur, Oil Paint
    and preset warp styles are approximations, split-grid warp meshes aren't
    drawn, and filter masks aren't written back to PSD.
  - Adjustments: Hue / Saturation is within a few levels of Photoshop
    (rounding); Shadows / Highlights and Smooth gradients are approximate,
    and noise gradients use FMXPaint's own colours for a seed. 32-bit values
    above white are clipped on open. Photoshop's Vibrance layers show
    Photoshop's pixels; Selective Colour and modern Brightness / Contrast
    are close but not exact; 16-bit Curves aren't checked against Photoshop. In
    CMYK files adjustments work on the layers' real inks (modern Brightness /
    Contrast is approximate); in Lab files they apply in RGB. Layer effects,
    knockout and some clipping setups in CMYK files fall back to inks
    rebuilt from RGB.
  - Text: edited text is drawn with the installed fonts, so it may differ
    slightly from Photoshop; missing fonts are replaced, with a warning.
    Horizontal and vertical scale aren't drawn. Warp styles other than Arc
    are approximations. Right-to-left text has no explicit direction
    controls or bracket pairing; fonts that kern only through OpenType
    (GPOS) aren't kerned, and kerning pairs come from the font only on
    Windows.
  - Files written by FMXPaint with edited text, smart objects or layer
    effects are checked with psd-tools, not yet in Photoshop itself.
- PDF: text and vector pages are rendered by the Windows PDF renderer
  (Windows 10 / 11); otherwise only the images on a page are imported.
- SVG: the BackgroundImage filter input is treated as empty, and text on a
  path ignores `textLength` and stretching. SVG export writes each layer,
  or the flattened image, as an embedded picture.
- HEIC needs the Windows HEIF / HEVC extensions; macOS is not supported.
- AI: Replicate calls are tested against recorded responses only; local
  ONNX models need the 64-bit build (ONNX Runtime ships no 32-bit DLL).
