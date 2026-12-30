# FxCodecs: FMXPaint's codecs in your own projects

FMXPaint reads and writes its image formats with its own Object Pascal
code: an AV1 encoder and decoder for AVIF, WebP lossy and lossless, layered
PSD / PSB, 16-bit PNG and TIFF, and more. FxCodecs lets Delphi and
Lazarus / Free Pascal programs use those codecs through a small API. You
don't need DLLs or any other libraries.

- `lib/FxCodecs.pas` loads and saves images (`TFxImage`, `FxLoadImage`,
  `FxSaveImage`, option records, format list).
- `lib/FxPsd.pas` gives access to layered documents (`TFxPsdDocument`):
  it lists the layers of a PSD / PSB, reads their pixels and masks, gets the
  composite, and builds a new PSD from layers.
- `lib/FxCodecs.FMX.pas` is for FireMonkey. It adds the formats to
  `TBitmapCodecManager`, so `TBitmap.LoadFromFile` / `SaveToFile` and
  `TImage` handle them.
- `lib/FxCodecs.VCL.pas` is for the VCL. It adds `TGraphic` classes
  (`TAvifImage`, `TWebPImage`, `TPsdImage`, …) registered with `TPicture`.
- `lib/lcl/FxCodecs.LCL.pas` is for the LCL. It adds `TGraphic` classes
  registered with `TPicture`.
- `lib/FxCodecs.FPImage.pas` is for Free Pascal's FPImage. It adds a reader
  and writers for `TFPCustomImage`.

FxCodecs and FxPsd are the stable API. Everything under `src/` (the `Img*`
units) is FMXPaint's engine and may change from one version to the next.

Licence: MIT, like the rest of FMXPaint (see `LICENSE`).

## Installing

### Delphi (RAD Studio 11, 12, 13)

The packages are in `packages/delphi/`. Open `FxCodecs.groupproj`, or each
project on its own in this order:

| Package | Kind | Requires | Contains |
|---|---|---|---|
| `FxCodecsRT` | runtime | `rtl` | `FxCodecs`, `FxPsd` and the engine units they use |
| `FxCodecsFMX` | runtime | `rtl`, `fmx`, `FxCodecsRT` | `FxCodecs.FMX` |
| `FxCodecsVCL` | runtime | `rtl`, `vcl`, `FxCodecsRT` | `FxCodecs.VCL` |
| `FxCodecsDsgn` | design time | `rtl`, `FxCodecsRT` | `FxCodecsReg` (puts `TFxPsdDocument` on the *FMXPaint* palette page) |

1. Build `FxCodecsRT`, `FxCodecsFMX` and `FxCodecsVCL` for every platform
   you use. Build Win32 as well, because the IDE loads 32-bit packages.
2. Install `FxCodecsDsgn` with *Component > Install Packages* or by
   right-clicking it in the Projects window. This step is optional.
3. Add `lib` to the project's search path. You can also add the package
   output folder.

All packages use `{$LIBSUFFIX AUTO}`, so for RAD Studio 13 the files are
`FxCodecsRT370.bpl`, and so on. One engine variable, the
`ImgTiff.TiffLastCmyk` threadvar, is compiled into the runtime package with
its "threadvar in a package" warning turned off. Use the API instead of
that variable.

You don't need the packages. You can also compile the sources into your
program: add `lib` and `src` to the project's search path, then add
`FxCodecs` (and `FxCodecs.FMX` or `FxCodecs.VCL`) to a uses clause. The
samples work this way.

### Lazarus / Free Pascal

The packages are in `packages/lazarus/`:

- `fmxpaint_codecs.lpk` contains `FxCodecs`, `FxPsd`, `FxCodecs.FPImage`
  and the engine. It needs FCL only, so it also works in console and
  server programs.
- `fmxpaint_codecs_lcl.lpk` contains `FxCodecs.LCL`, the `TPicture`
  formats. It requires `fmxpaint_codecs` and LCL.

Open the packages in *Package > Open Package File* and compile them, then
add `fmxpaint_codecs_lcl` (or `fmxpaint_codecs`) to your project's
required packages. From the command line:

```bash
lazbuild packages/lazarus/fmxpaint_codecs.lpk
lazbuild packages/lazarus/fmxpaint_codecs_lcl.lpk
```

Without the packages, use `fpc -Mdelphi -Fusrc -Fisrc -Fulib yourprogram.dpr`.

## Loading and saving: `FxCodecs`

```pascal
uses FxCodecs;

var
  Img: TFxImage;
  Opt: TFxSaveOptions;
begin
  Img := FxLoadImage('photo.avif');          // the format comes from the bytes
  try
    WriteLn(Img.Width, 'x', Img.Height, ', ', Img.BitsPerChannel, ' bits');
    FxSaveImage(Img, 'photo.png');           // the format comes from the name

    Opt := FxDefaultSaveOptions;
    Opt.WebP.Lossless := True;
    FxSaveImage(Img, 'photo.webp', Opt);

    Opt := FxDefaultSaveOptions;
    Opt.Avif.Quality := 60;                  // 100 = lossless
    Opt.Avif.Speed := 4;                     // 0 = smallest file .. 10 = fastest
    Opt.Avif.BitDepth := 10;
    FxSaveImage(Img, 'small.avif', Opt);
  finally
    Img.Free;
  end;
end;
```

- **`TFxImage`** holds BGRA pixels with straight (not premultiplied)
  alpha, at 8 or 16 bits per channel. It also holds the file's
  `IccProfile` (empty means sRGB), its `DPI` and its `SourceFormat`.
  - Pixel access: `Scanline8` / `Scanline16`, `GetPixel8` / `SetPixel8`
    (and the 16-bit versions).
  - Conversions: `ConvertToBits(8 or 16)`, `ConvertToSRGB`, `Resize`
    (bilinear).
  - Copying: `Clone`, `Assign`, `CopyToPremultiplied` /
    `CopyFromPremultiplied` (for framework bitmaps).
- **Loading:** `FxLoadImage(FileName | Stream [, TFxLoadOptions])` and
  `FxLoadImageFromBytes`.
  - The format comes from the data. `Options.Format` is used only for data
    without a signature (TGA, WBMP).
  - `Force8Bit` always returns 8 bits per channel.
  - `PsdComposite` chooses the PSD composite: rendered by FMXPaint
    (`pcRendered`), the one stored in the file (`pcStored`), or `pcAuto`.
    `pcAuto` renders unless the file uses something FMXPaint draws only
    approximately and a stored composite exists.
- **Saving:** `FxSaveImage(Img, FileName | Stream, [Ext,] [TFxSaveOptions])`
  and `FxSaveImageToBytes`.
  - The options have one record per format: `Avif`, `WebP`, `Jpeg`, `Png`,
    `Tiff`, `Psd`, `Gif`.
  - `EmbedIcc` writes the image's profile into PNG, JPEG, TIFF, WebP, PSD
    and AVIF.
  - 16-bit images are saved at 16 bits where the format allows it (AVIF at
    10 bits). Otherwise they are reduced to 8 bits.
- **Formats:** `FxFormatCount` / `FxFormat(I)` / `FxFindFormat` return a
  `TFxFormatInfo` (extensions, description, load / save, bit depths,
  layered, ICC).
  - `FxCanLoad`, `FxCanSave`, `FxDetectFormat(Stream)` (keeps the stream
    position).
  - `FxImageSize(FileName, W, H)`.
  - `FxLoadFilter` / `FxSaveFilter` return dialog filters.
- **Errors** raise `EFxImage`.
- **Threads:** every call is thread-safe. The engine keeps some state in
  globals, so one lock serialises loads and saves.
  - `FxSetThreads(N)` sets the worker threads of the AVIF encoder, colour
    conversion and the 16-bit compositor (0 = one per CPU).
  - Free Pascal programs on Unix that use more than one thread need
    `cthreads` as their first unit.

## Layered documents: `FxPsd`

```pascal
uses FxCodecs, FxPsd;

var
  Doc: TFxPsdDocument;
  I: Integer;
  L: TFxLayerInfo;
  Img: TFxImage;
begin
  Doc := TFxPsdDocument.Create(nil);
  try
    Doc.LoadFromFile('design.psd');
    for I := Doc.LayerCount - 1 downto 0 do      // index 0 is the bottom layer
    begin
      L := Doc.Layers[I];
      WriteLn(StringOfChar(' ', 2 * L.Depth), L.Name, ' ', L.BlendMode, ' ', L.Opacity);
    end;
    Img := Doc.GetLayerImage(0);                  // the layer's pixels, at its bounds
    Img.Free;
    Img := Doc.GetComposite(pcRendered);          // or pcStored / pcAuto
    FxSaveImage(Img, 'design.png');
    Img.Free;
  finally
    Doc.Free;
  end;
end;
```

`TFxLayerInfo` describes each layer:

- **Identity and position:** `Name`, `Kind` (`lkPixels`, `lkText`,
  `lkSmartObject`, `lkFill`, `lkAdjustment`, `lkGroup`, `lkOther`), the
  bounds `Left` / `Top` / `Width` / `Height`.
- **Blending:** `Opacity` and `FillOpacity` (0..255), `BlendMode` (a name)
  and `BlendKey` (the four-letter PSD key), `Visible`, `Locked`, `Clipped`,
  `Knockout`.
- **Tree:** `Depth` and `Parent` (the index of the group the layer is in).
- **Masks:** `HasMask`, `MaskEnabled`, the mask bounds, `MaskDefault`,
  `HasVectorMask`.
- **Text:** `Text`, the layer's text.
- **Smart objects:** `SmartFileType` and `SmartFileName` (filled in when
  FMXPaint took over the embedded file), `SmartFilters`.
- **Effects and adjustments:** `HasEffects`, `Effects` (the names of the
  effects that are on), `AdjustmentKind`.

`RenderNotes` says what FMXPaint draws only approximately in this file.
`GetLayerMask(I)` returns a layer mask as a grey image.

Building a new PSD:

```pascal
Doc := TFxPsdDocument.Create(nil);
try
  Doc.NewDocument(800, 600);                       // 8 bits; NewDocument(W, H, 16) for 16
  Doc.AddLayer(Background, 'Background');
  Doc.BeginGroup('Logo');
  I := Doc.AddLayer(Logo, 'Logo', 40, 30, 200, 'mul ');  // left, top, opacity, blend key
  Doc.SetLayerMask(I, MaskImage, 40, 30);
  Doc.EndGroup;
  Doc.AddLayer(Shadow, 'Shadow', 44, 34);
  Doc.SetLayerClipped(Doc.LayerCount - 1, True);
  Doc.SaveToFile('out.psd');                       // .psb and .fxp are layered too
finally
  Doc.Free;
end;
```

You can also change layers: `SetLayerName`, `SetLayerVisible`,
`SetLayerOpacity`, `SetLayerFillOpacity`, `SetLayerBlendMode`,
`SetLayerClipped`, `SetLayerPixels` and `DeleteLayerMask`.
`FxBlendKeyCount` / `FxBlendKey(I)` / `FxBlendKeyName` list the blend
modes.

Other formats also open as documents. A multi-page TIFF, an animated GIF
or WebP and an ICO get one layer per page or frame; only the first is
visible. A layered `.fxp` keeps its layers, and any other image becomes one
layer. Saving to a format other than PSD, PSB or
`.fxp` writes the composite. The design-time package puts the component on
the palette. Setting `FileName` loads the file.

## FireMonkey: `FxCodecs.FMX`

```pascal
uses FxCodecs.FMX;   // that's all

Image1.Bitmap.LoadFromFile('photo.avif');
Image1.Bitmap.SaveToFile('copy.webp');
OpenDialog1.Filter := TBitmapCodecManager.GetFilterString;   // lists the new formats
```

**Default formats.** By default the unit registers the formats FMX cannot
read on any platform:

- AVIF, WebP, PSD, PSB, QOI, DDS
- TGA, PCX, PNM, SGI, Sun Raster
- XPM, XBM, WBMP, Farbfeld
- SVG / SVGZ

FMX keeps its own BMP, JPEG, PNG, GIF, TIFF and ICO codecs.

**Using FxCodecs for formats FMX already handles.** Call, for example,
`FxRegisterFmxFormats('.png;.tif;.jpg')`. This gives you ICC handling,
CMYK JPEG, and the same results on every platform. FMX bitmaps hold 8 bits
per channel.

**Options:**

- `TBitmapCodecSaveParams.Quality` sets the AVIF, WebP and JPEG quality.
- `FxFmxSaveOptions` and `FxFmxLoadOptions` hold the other options.
- `FxFmxConvertToSRGB` converts colour-managed files to sRGB on load.

**Helpers:** `FxImageToBitmap`, `FxBitmapToImage`, `FxImageToSurface` and
`FxSurfaceToImage` convert between `TFxImage` and FMX bitmaps or surfaces.

## VCL: `FxCodecs.VCL`

```pascal
uses FxCodecs.VCL;

Image1.Picture.LoadFromFile('photo.avif');      // a TAvifImage
Avif := TAvifImage.Create;
Avif.Assign(Image1.Picture.Graphic);
Avif.SaveOptions.Avif.Quality := 70;
Avif.SaveToFile('copy.avif');
```

**Registered classes:** `TAvifImage`, `TWebPImage`, `TPsdImage`,
`TPsbImage`, `TQoiImage`, `TTgaImage`, `TDdsImage`, `TPcxImage`,
`TPnmImage`, `TSgiImage`, `TRasImage`, `TXpmImage`, `TXbmImage`,
`TWbmpImage`, `TFarbfeldImage` and `TFxSvgImage`.

**`THeifAv1Image`** reads AV1-coded HEIF. It is not registered, so
Windows' own HEIF codec keeps `.heic`.

**How the classes work:**

- They descend from `TBitmap`, as a 32-bit bitmap with `afDefined` alpha.
- `SourceBits` and `IccProfile` keep the file's bit depth and colour
  profile.
- `TOpenPictureDialog` lists the formats.
- `FxRegisterVclFormat` registers a class for other extensions.

## Lazarus LCL and FPImage

`FxCodecs.LCL` registers these classes with `TPicture`, so `TImage` and
the picture dialogs handle the formats:

- `TAvifImage`, `TWebPImage`
- `TPsdImage`, `TPsbImage`
- `TTgaImage`, `TPcxImage`, `TQoiImage`, `TDdsImage`
- `TSgiImage`, `TRasImage`, `TXbmImage`, `TWbmpImage`, `TFarbfeldImage`

These are the formats the LCL has no class for.

`FxCodecs.FPImage` registers the same formats, plus HEIF (read only), with
FPImage (`ImageHandlers`). This means `TFPMemoryImage.LoadFromFile` and
`SaveToFile` work in console programs too. To use the AVIF, WebP or PSD
writer directly, use `TFxAvifFPWriter`, `TFxWebPFPWriter` and the other
writer classes; their `Options` field holds the save options.

## Samples

- `samples/fmx/FxViewerFmx`: a FireMonkey window that opens any supported
  file into a `TImage` and saves it as AVIF, WebP or PSD. Use
  `FxViewerFmx file [/save:out.ext]` from the command line.
- `samples/vcl/FxViewerVcl`: the same with the VCL (`TOpenPictureDialog`,
  `TImage`).
- `samples/console/PsdDump`: prints a PSD's layer tree, and writes every
  layer, every mask and the composite as PNG when you give an output
  folder. It builds with Delphi (`PsdDump.dproj`) and with Free Pascal:

```bash
fpc -Mdelphi -Fusrc -Fisrc -Fulib -FUbuild -FEbuild samples/console/PsdDump.dpr
build/PsdDump design.psd outdir
```

## Formats

"16" means 16 bits per channel are kept on load or written on save.
Everything else is 8 bits.

| Format | Extensions | Read | Write | Bits | ICC | Notes |
|---|---|---|---|---|---|---|
| AVIF | .avif | yes | yes | 16 / 16 | yes | own AV1 codec; 8/10/12-bit, 4:2:0 / 4:4:4, alpha, lossless at quality 100; multi-threaded encoder |
| WebP | .webp | yes | yes | 8 | yes | lossy and lossless, alpha; animations load as the first frame |
| Photoshop | .psd, .psb | yes | yes | 16 / 16 | yes | layers, groups, masks, clipping, blend modes, effects, text, smart objects, adjustments (rendered); RGB, grey, indexed, CMYK, Lab, bitmap, duotone, multichannel; 8/16/32-bit read |
| PNG | .png | yes | yes | 16 / 16 | yes | 1–16 bits, palette, alpha |
| TIFF | .tif, .tiff | yes | yes | 16 / 16 | yes | LZW, Deflate, PackBits, none; CMYK; multi-page (`FxLoadImage` returns the first page, `TFxPsdDocument` returns one layer per page) |
| JPEG | .jpg, .jpeg, .jpe, .jfif | yes | yes | 8 | yes | baseline and progressive; CMYK / YCCK read; quality, 4:2:0 / 4:4:4, greyscale |
| GIF | .gif | yes | yes | 8 | – | animation loads as the first frame; palette with dithering on save |
| BMP | .bmp, .dib | yes | yes | 8 | – | |
| TGA, PCX | .tga, .pcx | yes | yes | 8 | – | |
| PNM | .ppm, .pgm, .pbm, .pnm | yes | yes | 8 | – | |
| QOI, DDS | .qoi, .dds | yes | yes | 8 | – | DDS: uncompressed and DXT1–5 read |
| SGI, Sun Raster | .sgi, .rgb, .rgba, .bw, .ras | yes | yes | 8 | – | |
| XPM, XBM, WBMP, Farbfeld | .xpm, .xbm, .wbmp, .ff | yes | yes | 8 | – | |
| ICO, CUR | .ico, .cur | yes | yes | 8 | – | loads the largest image; saves standard square icon sizes |
| SVG | .svg, .svgz | yes | yes | 8 | – | rasterised at 96 DPI; saving embeds the image in an SVG |
| PDF | .pdf | yes | yes | 8 | – | first page rasterised; saving writes a one-page image PDF |
| FMXPaint | .fxp | yes | yes | 16 / 16 | yes | layered; the editor's own format |
| HEIF | .heic, .heif | AV1 only | – | 16 | yes | HEVC-coded photos are not supported |

## Platform notes

- **Platforms.** Everything is Object Pascal with no platform code, so the
  codecs work wherever Delphi or Free Pascal compiles. The Delphi packages
  are set up for Win32 and Win64. Add platforms in the project options.
- **Not included.** These features of the FMXPaint application are left
  out because they need Windows' system codecs (WIC):
  - HEVC-coded HEIC
  - JPEG XL
  - camera RAW files

  The VCL leaves `.heic` to Windows' own `TWICImage`.
- **Frameworks.** FMX and VCL bitmaps are 8 bits per channel and
  premultiplied. For 16-bit data and ICC profiles, use `TFxImage` through
  the API.
- **Memory.** Images are held in memory whole: an 8-bit image takes 4 bytes
  per pixel, a 16-bit image 8 bytes.
