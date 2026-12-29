program TestAcquireWin;

(* Delphi build of tests/TestAcquire (Win32 and Win64): the same checks,
   including the TWAIN structure layout for the pointer size of the build.
   Run: TestAcquireWin.exe [work folder] *)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}
{$POINTERMATH ON}

uses
  SysUtils, Classes, Math,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgDib in '..\..\src\ImgDib.pas',
  ImgAcquire in '..\..\src\ImgAcquire.pas',
  ImgTwain in '..\..\src\ImgTwain.pas',
  ImgWia in '..\..\src\ImgWia.pas',
  FakeTwain in '..\..\tests\FakeTwain.pas';

{$I ..\..\tests\TestAcquireBody.inc}
