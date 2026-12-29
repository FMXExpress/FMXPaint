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
- **Objects (layers)** with opacity, visibility, lock, thumbnails, drag to
  reorder, merge down and flatten.
- **Layer groups**: nested, collapsible, with their own opacity and blend
  mode (Pass Through by default). Object > Group (Ctrl+G) / Ungroup
  (Ctrl+Shift+G).
- **Layer masks**: reveal / hide all or from the selection, paint on the
  mask, disable (Shift-click), view alone (Alt-click), link, apply, delete.
- **Clipping masks**: Object > Create Clipping Mask (Ctrl+Alt+G).
- **Blend modes**: the full Photoshop set in Photoshop's order (Normal,
  Dissolve, Darken, Multiply, Colour Burn, Linear Burn, Darker Colour,
  Lighten, Screen, Colour Dodge, Linear Dodge, Lighter Colour, Overlay,
  Soft Light, Hard Light, Vivid Light, Linear Light, Pin Light, Hard Mix,
  Difference, Exclusion, Subtract, Divide, Hue, Saturation, Colour,
  Luminosity), at 8 and 16 bits.
- **Adjustment layers** (non-destructive): Levels, Curves, Brightness/
  Contrast, Hue/Saturation, Colour Balance, Invert, Threshold, Posterize,
  Gradient Map, Channel Mixer, Photo Filter, Exposure, Black & White, and a
  Filter layer that runs any effect live.
- **Masks / selections**: rectangle (with Fixed Ratio and Fixed Size),
  ellipse, lasso, polygon, magic wand, colour range, feather, grow, shrink,
  saved mask channels.
- **Painting**: brush, airbrush, pencil, eraser, clone, smudge, blur /
  sharpen, dodge / burn, sponge, tint, colour replace, fill, gradients,
  shapes and text; brush presets panel.
- **Retouching**: Healing Brush and Spot Healing Brush (Poisson blending),
  Edit > Content-Aware Fill (PatchMatch), and a source circle for the clone
  and healing tools.
- **Effects**: 55+ effects with a live-preview gallery; tone tools (Levels,
  Curves, Auto Enhance); warps (perspective, free distort, mesh, lens
  correction, straighten); decorative frames.
- **Transforms**: object scale / rotate / flip with handles, image size,
  canvas size, crop.
- **Unlimited undo / redo** with a history panel and a memory cap.

### Precision and colour
- **16 bits per channel**: Image > Bit Depth. 16-bit PNG, TIFF and PSD,
  32-bit float TIFF / PSD and 10/12-bit AVIF open without being reduced.
  Effects, transforms, painting, healing, tone tools and colour conversion
  work at 16 bits; files save back at 16 bits (AVIF at 10 or 12).
- **ICC colour management** (pure Pascal engine, checked against
  LittleCMS): embedded profiles are read and written for PNG, JPEG, TIFF,
  WebP, AVIF, PSD, GIF and `.fxp`; Image > Colour Profile > Assign /
  Convert; a working space; display conversion through the profile of the
  monitor the window is on.
- **CMYK**: CMYK and YCCK JPEGs (decoded in Pascal, bit-exact with
  libjpeg), CMYK TIFF, CMYK PSD and CMYK images in PDFs are converted
  through their embedded profile, or a built-in generic CMYK profile.

### Workflow
- **Rulers, guides and grid** with snapping; units px, in, cm, mm, pt, pica.
- **Macros**: record, edit and play back actions (Macro menu); every
  command is recordable and macros can be run by **batch processing**
  over folders of images.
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
| PSD / PSB | yes | yes | native; layers, groups, layer and clipping masks, blend modes, adjustment layers; RGB, grey, indexed, CMYK, Lab, bitmap, duotone, multichannel; 8/16/32-bit; text and smart objects shown as Photoshop last drew them and preserved on save when unchanged |
| PNG | yes | yes | native; 1–16 bits, ICC / sRGB / gAMA / cHRM |
| JPEG | yes | yes | system codec; CMYK / YCCK through the native decoder |
| TIFF | yes | yes | native; multi-page, LZW / Deflate / PackBits, 8/16/32-bit float, CMYK |
| WebP | yes | yes | native; lossy and lossless, alpha, animation |
| AVIF | yes | yes | native AV1 decoder and encoder (multi-threaded); 8/10/12-bit |
| HEIC / HEIF | yes | – | through the operating system's codec (Windows) |
| Camera RAW, JPEG XL | yes | – | through the operating system's codecs where installed |
| GIF | yes | yes | native; animation, large-file streaming, high-colour GIFs |
| PDF | yes | yes | native; page picker, encrypted / damaged files; export one page per object or frame |
| SVG / SVGZ | yes | yes | native rasteriser at a chosen DPI; export as images per object |
| BMP, ICO, CUR, TGA, PCX, PPM / PGM / PBM | yes | yes | native |
| QOI, DDS, XPM, XBM, SGI, Sun Raster, WBMP, Farbfeld | yes | yes | native |

## Repository layout
- `src/` – the engine (FPC and Delphi). Main units:
  - `ImgCore` rasters, objects, documents, compositing; `ImgBlend` blend
    maths; `ImgLayers` groups, layer and clipping masks
  - `ImgUndo` undo / redo; `ImgMacro` macro engine; `ImgBatch` batch
  - `ImgFilters`, `ImgTone`, `ImgWarp`, `ImgTransform`, `ImgFrames` effects
    and transforms; `ImgAdjust` adjustment layers
  - `ImgPaint`, `ImgBrushPresets`, `ImgHeal` painting and retouching;
    `ImgMask`, `ImgChannels` selections
  - `ImgHiBit`, `ImgHiFx`, `ImgHiPaint`, `ImgHiHeal` 16 bits per channel
  - `ImgIcc`, `ImgIccIO`, `ImgCmyk`, `ImgDisplayProfile` colour management
  - `ImgGuides` rulers, guides, grid, snapping
  - formats: `ImgFile` (`.fxp`, BMP, TGA, PCX, PNM), `ImgPng`, `ImgTiff`,
    `ImgPsd` / `ImgPsdLayers`, `ImgGif`, `ImgWebP*`, `ImgAvif` / `ImgAv1*` /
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
- Adjustment layers, groups, layer masks and clipping composite at 8 bits
  in a 16-bit image (the result is widened); pixel data stays 16-bit.
- Photoshop `.8bf` plug-ins and batch processing work at 8 bits.
- PSD: layer effects (shadows, strokes, glows), smart filters and some
  adjustment types are not rendered; on open you can choose Photoshop's
  flattened preview instead. Adjustments in CMYK / Lab files are applied
  in RGB.
- PDF: text and vector pages are rendered by the Windows PDF renderer
  (Windows 10 / 11); otherwise only the images on a page are imported.
- SVG: no filters, patterns, markers or text on a path.
- HEIC needs the Windows HEIF / HEVC extensions; macOS is not supported.
- AI: Replicate calls are tested against recorded responses only; local
  ONNX models need the 64-bit build (ONNX Runtime ships no 32-bit DLL).
