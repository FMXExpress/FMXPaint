# Regenerating the README screenshots

The pictures in `docs/screenshots/` show original, procedurally generated
artwork only.

1. Make the layer artwork (Python 3 with numpy and Pillow):

       python3 make_layers.py /tmp/shots/layers

2. Build the demo documents with the engine (Free Pascal 3.2):

       fpc -Mdelphi -O2 -Fu../../../src -Fi../../../src -FU/tmp/shots/b -FE/tmp/shots/b MakeDemo.dpr
       /tmp/shots/b/MakeDemo /tmp/shots/layers /tmp/shots/demo

   This writes `lake-at-dusk.fxp`, `lake-at-dusk.psd` and `blend-modes.psd`.
   `make_layers.py` also writes `pebbles.png`, used for the effects gallery.

3. Open the files in FMXPaint from a neutral folder (the shots use
   `C:\samples`), with the window at 1460 x 950. The "Lake at Dusk" title
   was typed with the Text tool (Arial, 46 px, bold, #3A2E6E) and saved
   back into the `.fxp`; the macro "Dusk grade" was recorded with
   Macro > Record (a Photo Filter and a Vibrance adjustment layer).

4. Capture the window, then shrink the PNGs:

       pngquant --quality 75-95 --speed 1 --strip --output out.png in.png
       optipng -o5 out.png

   (`psd-blend-modes.png` is only run through optipng: its smooth
   gradients dither badly at 256 colours.)
