# FMXPaint

An original object-and-mask raster editor in Object Pascal, with a workflow
modeled on late-90s editors such as Micrografx Picture Publisher 8/9:
objects (layers), masks, 55 effects with a live-preview gallery, unlimited
undo, and web / animated-GIF output.

## Layout
- `src/`: the engine. Pure Object Pascal using `{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}`;
  it builds with FPC 3.2 (Delphi mode) and Delphi.
  - `ImgCore`: rasters, masks, objects, document, blend modes, transforms
  - `ImgFilters`: 55 effects in 9 categories
  - `ImgMask`: rect/ellipse/lasso/wand/color-range, feather/grow/shrink, object from mask
  - `ImgPaint`: brush engine (11 tools), fill, gradients, shapes
  - `ImgUndo`: unlimited undo/redo with shared snapshot buffers and a memory cap
  - `ImgFile`: native `.fxp`, BMP, TGA, PCX, PPM/PGM/PBM
  - `ImgGif`: GIF87a/89a codec, median-cut quantizer, animation from objects
  - `ImgTransform`: object scale/rotate/flip (bicubic, premultiplied)
  - `ImgBrushPresets`: brush preset list, built-ins, INI save/load, stroke previews
- `app/`: the FireMonkey UI (Delphi only; FMX does not exist for FPC). Forms are built in code, so there are no `.fmx` files.
- `tests/`: FPC console test suites.

## Build
FMX app: open `app/FMXPaint.dproj` in RAD Studio and build Win32/Win64.

Engine tests (FPC):
```bash
fpc -Mdelphi -O2 -Fusrc -FUbuild -FEbuild tests/TestFilters.dpr && build/TestFilters
```
