program TestWeb;

(*
  FMXPaint - engine tests for ImgWeb (image maps, slicing, .fxmap files).
  Console program; prints PASS/FAIL lines and exits with code 1 on failure.
  HTML output is compared byte for byte.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgWeb;

const
  LF = #10;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS  ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL  ', Msg);
  end;
end;

procedure CheckStr(const Got, Expected, Msg: string);
begin
  Check(Got = Expected, Msg);
  if Got <> Expected then
  begin
    WriteLn('---- expected ----');
    Write(Expected);
    WriteLn('---- got ----');
    Write(Got);
    WriteLn('------------------');
  end;
end;

procedure TestEscape;
begin
  CheckStr(HtmlEscape('a&b<c>"d''e'), 'a&amp;b&lt;c&gt;&quot;d&#39;e', 'HtmlEscape all five');
  CheckStr(HtmlEscape('plain text'), 'plain text', 'HtmlEscape no-op');
  CheckStr(HtmlEscape('&amp;'), '&amp;amp;', 'HtmlEscape is not idempotent (escapes &)');
  CheckStr(SanitizeHtmlName('My Map #1'), 'My_Map_1', 'SanitizeHtmlName');
  CheckStr(SanitizeHtmlName('!!!'), 'map', 'SanitizeHtmlName empty -> map');
end;

procedure TestShapes;
var
  H: THotspot;
begin
  H := THotspot.Create(hsRect);
  try
    H.SetRect(110, 80, 10, 20);
    CheckStr(H.CoordsText, '10,20,110,80', 'rect normalised coords');
    CheckStr(H.ShapeText, 'rect', 'rect shape text');
    Check(H.Contains(10, 20) and H.Contains(109.5, 79.5), 'rect contains inside');
    Check(not H.Contains(110, 50) and not H.Contains(5, 50), 'rect excludes outside');
    H.Offset(-20, 5);
    CheckStr(H.CoordsText, '-10,25,90,85', 'rect offset');
    H.ClampTo(100, 100);
    CheckStr(H.CoordsText, '0,25,100,85', 'rect clamp moves inside');
    H.SetCircle(50, 60, -25);
    CheckStr(H.CoordsText, '50,60,25', 'circle coords (abs radius)');
    CheckStr(H.ShapeText, 'circle', 'circle shape text');
    Check(H.Contains(50, 84) and not H.Contains(50, 86), 'circle contains');
    Check((H.Bounds.Left = 25) and (H.Bounds.Bottom = 85), 'circle bounds');
    H.Shape := hsPolygon;
    H.ClearPoints;
    H.AddPoint(0, 0);
    H.AddPoint(100, 0);
    Check(not H.IsValid, 'polygon with 2 points invalid');
    H.AddPoint(0, 100);
    Check(H.IsValid, 'triangle valid');
    CheckStr(H.CoordsText, '0,0,100,0,0,100', 'poly coords');
    CheckStr(H.ShapeText, 'poly', 'poly shape text');
    Check(H.Contains(10, 10) and not H.Contains(60, 60), 'triangle contains');
  finally
    H.Free;
  end;
end;

function MakeList: THotspotList;
var
  H: THotspot;
begin
  Result := THotspotList.Create;
  Result.MapName := 'nav map';
  H := Result.AddRect(10, 20, 110, 80, 'https://example.com/?a=1&b=2');
  H.Alt := 'Home "page"';
  H.Title := 'Go <home>';
  H.Target := '_blank';
  H.Name := 'home';
  H := Result.AddCircle(200, 50, 30, 'about.html');
  H.Alt := 'About';
  H := THotspot.Create(hsPolygon);
  H.AddPoint(5, 100);
  H.AddPoint(60, 140);
  H.AddPoint(5, 180);
  H.Alt := 'Tom''s';
  H.Target := '_top';   (* no URL: target is not written *)
  Result.Add(H);
  (* invalid hotspot is skipped *)
  Result.AddRect(1, 1, 1, 50, 'x.html');
end;

procedure TestHtml;
var
  L: THotspotList;
  Expected: string;
begin
  L := MakeList;
  try
    CheckStr(BuildAreaTag(L[1]),
      '<area shape="circle" coords="200,50,30" href="about.html" alt="About">',
      'area tag circle');
    Expected :=
      '<map name="nav_map">' + LF +
      '  <area shape="rect" coords="10,20,110,80" href="https://example.com/?a=1&amp;b=2" alt="Home &quot;page&quot;" title="Go &lt;home&gt;" target="_blank">' + LF +
      '  <area shape="circle" coords="200,50,30" href="about.html" alt="About">' + LF +
      '  <area shape="poly" coords="5,100,60,140,5,180" alt="Tom&#39;s">' + LF +
      '</map>' + LF;
    CheckStr(BuildMapHtml(L), Expected, 'map html exact');
    CheckStr(BuildImageTag(L, 'pics/a b.png', 'Nav & bar', 320, 200),
      '<img src="pics/a b.png" width="320" height="200" alt="Nav &amp; bar" usemap="#nav_map">',
      'img tag exact');
    Expected :=
      '<!DOCTYPE html>' + LF +
      '<html lang="en">' + LF +
      '<head>' + LF +
      '<meta charset="utf-8">' + LF +
      '<title>Site &amp; map</title>' + LF +
      '</head>' + LF +
      '<body>' + LF +
      '<img src="nav.png" width="320" height="200" alt="Site &amp; map" usemap="#nav_map">' + LF +
      '<map name="nav_map">' + LF +
      '  <area shape="rect" coords="10,20,110,80" href="https://example.com/?a=1&amp;b=2" alt="Home &quot;page&quot;" title="Go &lt;home&gt;" target="_blank">' + LF +
      '  <area shape="circle" coords="200,50,30" href="about.html" alt="About">' + LF +
      '  <area shape="poly" coords="5,100,60,140,5,180" alt="Tom&#39;s">' + LF +
      '</map>' + LF +
      '</body>' + LF +
      '</html>' + LF;
    CheckStr(BuildMapPage(L, 'nav.png', 'Site & map', 320, 200), Expected, 'full page exact');
    Check(L.HitTest(50, 50) = 0, 'hit test rect');
    Check(L.HitTest(200, 70) = 1, 'hit test circle');
    Check(L.HitTest(20, 140) = 2, 'hit test polygon');
    Check(L.HitTest(300, 190) = -1, 'hit test none');
    L.Move(1, 0);
    Check(L[0].Shape = hsCircle, 'Move reorders');
  finally
    L.Free;
  end;
end;

procedure TestFxMap;
var
  L, L2: THotspotList;
  SL: TStringList;
  FN: string;
  Expected: string;
begin
  L := MakeList;
  L2 := THotspotList.Create;
  SL := TStringList.Create;
  try
    L[0].Title := 'line1' + LF + 'back\slash';
    L.ImageWidth := 320;
    L.ImageHeight := 200;
    L.SaveToStrings(SL);
    Check(SL[0] = FXMapHeader, 'fxmap header');
    Check(SL.IndexOf('title=line1\nback\\slash') >= 0, 'fxmap escapes newline and backslash');
    Check(SL.IndexOf('points=5,100 60,140 5,180') >= 0, 'fxmap polygon points line');
    Check(SL.IndexOf('radius=30') >= 0, 'fxmap circle radius line');
    FN := GetTempDir + 'fxtest_web.fxmap';
    L.SaveToFile(FN);
    L2.LoadFromFile(FN);
    DeleteFile(FN);
    Check(L2.Count = L.Count, 'fxmap round trip count');
    Check((L2.MapName = 'nav map') and (L2.ImageWidth = 320) and (L2.ImageHeight = 200),
      'fxmap round trip header fields');
    Expected := BuildMapHtml(L);
    CheckStr(BuildMapHtml(L2), Expected, 'fxmap round trip gives identical HTML');
    Check(L2[0].Title = L[0].Title, 'fxmap round trip multi-line title');
    Check((L2[0].Name = 'home') and (L2[0].Target = '_blank'), 'fxmap round trip name/target');
    Check((L2[1].Shape = hsCircle) and (L2[1].Radius = 30), 'fxmap round trip circle');
    Check((L2[2].Shape = hsPolygon) and (L2[2].PointCount = 3), 'fxmap round trip polygon');
    SL.Clear;
    SL.Add('not a map');
    try
      L2.LoadFromStrings(SL);
      Check(False, 'bad header rejected');
    except
      on E: EImgWeb do Check(True, 'bad header rejected');
    end;
    (* clone independence *)
    L2.Assign(L);
    L2[0].Offset(1, 1);
    Check(L[0].Points[0].X = 10, 'Assign deep-copies points');
  finally
    SL.Free;
    L2.Free;
    L.Free;
  end;
end;

procedure TestObjects;
var
  Doc: TImgDocument;
  O: TImgObject;
  L: THotspotList;
  N, X, Y: Integer;
begin
  Doc := TImgDocument.Create(200, 100, clWhitePx);
  L := THotspotList.Create;
  try
    Doc[0].Name := 'Background';
    O := TImgObject.Create('Logo & Co', 50, 40);
    for Y := 5 to 24 do
      for X := 10 to 29 do
        O.Raster[X, Y] := MakePixel(255, 0, 0, 200);
    O.Left := 30;
    O.Top := 20;
    Doc.AddObject(O);
    O := TImgObject.Create('Empty', 20, 20);
    Doc.AddObject(O);
    O := TImgObject.Create('Hidden', 20, 20);
    O.Raster.Clear(MakePixel(0, 0, 0, 255));
    O.Visible := False;
    Doc.AddObject(O);
    O := TImgObject.Create('Edge', 40, 40);
    O.Raster.Clear(MakePixel(0, 255, 0, 255));
    O.Left := 180;
    O.Top := -10;
    Doc.AddObject(O);
    N := AddHotspotsFromObjects(Doc, L);
    Check(N = 2, 'objects -> 2 hotspots (empty, hidden, background skipped)');
    if N = 2 then
    begin
      CheckStr(L[0].Name, 'Edge', 'top object first');
      CheckStr(L[0].CoordsText, '180,0,200,30', 'edge object clipped to image');
      CheckStr(L[1].Name, 'Logo & Co', 'hotspot named after object');
      CheckStr(L[1].CoordsText, '40,25,60,45', 'alpha bounds offset by object position');
      CheckStr(BuildAreaTag(L[1]), '<area shape="rect" coords="40,25,60,45" alt="Logo &amp; Co" title="Logo &amp; Co">',
        'object area tag (no URL yet)');
    end;
    L.Clear;
    N := AddHotspotsFromObjects(Doc, L, False);
    Check(N = 3, 'with base object');
    Check(L[2].CoordsText = '0,0,200,100', 'background is full image');
  finally
    L.Free;
    Doc.Free;
  end;
end;

procedure TestSlices;
var
  G: TSliceGrid;
  Src, S: TRaster;
  Expected: string;
  X, Y: Integer;
begin
  G := TSliceGrid.Create(300, 200);
  Src := TRaster.Create(300, 200);
  try
    Check((G.ColCount = 1) and (G.RowCount = 1), 'no cuts = one cell');
    Check(G.AddXCut(200) = 0, 'add x cut');
    Check(G.AddXCut(100) = 0, 'add x cut sorts');
    Check(G.AddXCut(100) = -1, 'duplicate x cut rejected');
    Check(G.AddXCut(0) = -1, 'border x cut rejected');
    Check(G.AddXCut(300) = -1, 'far border x cut rejected');
    Check(G.AddYCut(80) = 0, 'add y cut');
    Check((G.ColCount = 3) and (G.RowCount = 2), '3 x 2 cells');
    Check((G.ColWidth(0) = 100) and (G.ColWidth(1) = 100) and (G.ColWidth(2) = 100), 'col widths');
    Check((G.RowHeight(0) = 80) and (G.RowHeight(1) = 120), 'row heights');
    Check(G.FindXCut(103, 4) = 0, 'find cut within tolerance');
    Check(G.FindXCut(150, 4) = -1, 'find cut none');
    Check(G.MoveXCut(0, 250) = 1, 'move x cut past another re-sorts');
    Check((G.XCut(0) = 200) and (G.XCut(1) = 250), 'cuts after move');
    Check(G.MoveXCut(1, 200) = -1, 'move onto another cut merges');
    Check(G.XCutCount = 1, 'merged cut count');
    G.AddXCut(100);
    G.DeleteYCut(0);
    G.AddYCut(80);
    for Y := 0 to 199 do
      for X := 0 to 299 do
        Src[X, Y] := MakePixel(X mod 256, Y, 7);
    S := G.ExtractSlice(Src, 1, 2);
    try
      Check((S.Width = 100) and (S.Height = 120), 'slice size');
      Check((S[0, 0].R = 200) and (S[0, 0].G = 80) and (S[99, 119].R = 299 mod 256), 'slice pixels');
    finally
      S.Free;
    end;
    CheckStr(G.SliceFileName('img/hero', 1, 2, 'PNG'), 'img/hero_r2_c3.png', 'slice file name');
    G.Clear;
    G.AddXCut(100);
    G.AddYCut(80);
    Expected :=
      '<!DOCTYPE html>' + LF +
      '<html lang="en">' + LF +
      '<head>' + LF +
      '<meta charset="utf-8">' + LF +
      '<title>Hero</title>' + LF +
      '<style>' + LF +
      'table.slices { border-collapse: collapse; }' + LF +
      'table.slices td { padding: 0; }' + LF +
      'table.slices img { display: block; border: 0; }' + LF +
      '</style>' + LF +
      '</head>' + LF +
      '<body>' + LF +
      '<table class="slices" width="300">' + LF +
      '  <tr>' + LF +
      '    <td><img src="hero_r1_c1.gif" width="100" height="80" alt=""></td>' + LF +
      '    <td><img src="hero_r1_c2.gif" width="200" height="80" alt=""></td>' + LF +
      '  </tr>' + LF +
      '  <tr>' + LF +
      '    <td><img src="hero_r2_c1.gif" width="100" height="120" alt=""></td>' + LF +
      '    <td><img src="hero_r2_c2.gif" width="200" height="120" alt=""></td>' + LF +
      '  </tr>' + LF +
      '</table>' + LF +
      '</body>' + LF +
      '</html>' + LF;
    CheckStr(BuildSliceTablePage(G, 'hero', '.gif', 'Hero'), Expected, 'slice table page exact');
    Expected :=
      '<!DOCTYPE html>' + LF +
      '<html lang="en">' + LF +
      '<head>' + LF +
      '<meta charset="utf-8">' + LF +
      '<title>A &lt;b&gt;</title>' + LF +
      '<style>' + LF +
      '.slices {' + LF +
      '  display: grid;' + LF +
      '  grid-template-columns: 100px 200px;' + LF +
      '  grid-template-rows: 80px 120px;' + LF +
      '  width: 300px;' + LF +
      '}' + LF +
      '.slices img { display: block; }' + LF +
      '</style>' + LF +
      '</head>' + LF +
      '<body>' + LF +
      '<div class="slices">' + LF +
      '  <img src="h&amp;r_r1_c1.png" width="100" height="80" alt="">' + LF +
      '  <img src="h&amp;r_r1_c2.png" width="200" height="80" alt="">' + LF +
      '  <img src="h&amp;r_r2_c1.png" width="100" height="120" alt="">' + LF +
      '  <img src="h&amp;r_r2_c2.png" width="200" height="120" alt="">' + LF +
      '</div>' + LF +
      '</body>' + LF +
      '</html>' + LF;
    CheckStr(BuildSliceGridPage(G, 'h&r', '.png', 'A <b>'), Expected, 'slice css grid page exact');
    G.MakeUniform(3, 4);
    Check((G.ColCount = 3) and (G.RowCount = 4) and (G.XCut(0) = 100) and (G.YCut(0) = 50),
      'uniform grid');
    G.SetSize(150, 100);
    Check((G.XCutCount = 1) and (G.YCutCount = 1), 'SetSize drops cuts outside');
  finally
    Src.Free;
    G.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestEscape;
  TestShapes;
  TestHtml;
  TestFxMap;
  TestObjects;
  TestSlices;
  WriteLn;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
