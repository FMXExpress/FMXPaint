program TestAcquire;

(*
  FMXPaint - tests for scanner / camera import (console, FPC or Delphi).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src -Fu. TestAcquire.dpr
  Exit code 1 when any check fails.

  Covers:
  - TWAIN structure sizes and field offsets against values computed from
    the published twain.h with gcc (64-bit) and clang -m32 (32-bit),
  - packed DIBs: 1/2/4/8-bit palettes, 16-bit 555 and 565, 24-bit, 32-bit
    BI_RGB (reserved byte ignored) and with an alpha mask, core headers,
    bottom-up and top-down, odd widths, RLE8; cross-checked with ImgFile's
    BMP reader; damaged headers raise EDibError,
  - memory-transfer strips: every raw layout, tiles, padding, unknown
    image length, short buffers,
  - the TWAIN state machine against a fake DSM (tests/FakeTwain.pas):
    native and memory transfers, multi-page feeder, cancel and paper jam
    mid-batch, closing the source window, no-UI timeout, busy / missing /
    offline sources, TWAIN 2 callback and DSM memory functions, settings
    negotiation; after every scenario no state error, no leaked or locked
    handle, and the DSM is closed again,
  - the WIA logic against a mock backend: device choice, scan settings,
    feeder loop, errors, camera folders and import,
  - settings round trip and pages-to-documents.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}
{$POINTERMATH ON}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgDib, ImgAcquire, ImgTwain, ImgWia, FakeTwain;

{$I TestAcquireBody.inc}
