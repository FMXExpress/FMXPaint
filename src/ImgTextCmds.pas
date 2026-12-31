unit ImgTextCmds;

(*
  FMXPaint - macro commands for live text objects (ImgTextLayer), so the
  Text tool, the text options bar, File > Batch, macros and the agent
  panel all edit text the same way, one undo step per command:

    text.create   x y text font size bold italic color align tracking
                  leading antialias box-width box-height name
                  (point text: x, y = the first baseline's start; with
                  box-width > 0: paragraph text, x, y = the box's corner)
    text.replace  start length text       (length -1 = to the end)
    text.set      start length + any of: font size bold italic color
                  tracking leading (0 = auto) baseline underline strike
                  caps | align first-indent start-indent end-indent
                  space-before space-after auto-leading | antialias kind
                  box-width box-height
                  (character settings apply to [start, start+length),
                  paragraph settings to every paragraph it touches)
    text.model    data                    (the whole model, TTxModel.ToText)
    text.to-pixels                        (Object > Text > Convert to Pixels)
    text.transform xx xy yx yy tx ty      (textplus: the text's transform, as
                  Photoshop stores it: x' = xx x + yx y + tx,
                  y' = xy x + yy y + ty; scales, rotates, skews; stays text)
    text.warp     style bend horizontal vertical orientation
                  (textplus: Warp Text; style none removes the warp)
  text.set also takes kerning (metrics | optical | none) and kern (manual
  kerning after each character, 1/1000 em) (textplus), and hscale /
  vscale, the horizontal / vertical glyph scale (1 = 100 %, drawn from
  1 % to 1000 %) (text3), ligatures / dligatures (text15) and lang, the
  text's language (a BCP 47 code 'sr' or an OpenType tag 'SRB'; '' = the
  font's default), which picks the font's language forms (text16).

  The commands work on the active object. Text uses line feeds between
  paragraphs (the model keeps #13).

  TextEditSteps turns an editing session (the model before and after) into
  the shortest list of these commands that reproduces it: one text.replace
  for the typed text, text.set steps for the style and paragraph changes,
  and text.model when nothing shorter gives exactly the same model.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMacro, ImgTextLayer;

const
  TextCmdCreate = 'text.create';
  TextCmdReplace = 'text.replace';
  TextCmdSet = 'text.set';
  TextCmdModel = 'text.model';
  TextCmdToPixels = 'text.to-pixels';
  TextCmdTransform = 'text.transform'; (* textplus *)
  TextCmdWarp = 'text.warp';           (* textplus *)

(* textplus: the warp settings of a text.warp step into M *)
procedure TextApplyWarp(M: TTxModel; P: TMacroParams);
(* textplus: text.warp parameters for the model's warp *)
procedure TextWarpParams(M: TTxModel; P: TMacroParams);

(* the model-level parts of the commands (no rendering) *)
procedure TextApplyReplace(M: TTxModel; P: TMacroParams);
procedure TextApplySet(M: TTxModel; P: TMacroParams);
(* adds to Steps the commands that turn Before into After (models are not
   changed) *)
procedure TextEditSteps(Before, After: TTxModel; Steps: TMacro);
(* parameters of text.create for a model's first run and placement *)
procedure TextCreateParams(M: TTxModel; P: TMacroParams);
(* the active object as a text object; raises EMacroError otherwise *)
function ActiveTextObject(Doc: TImgDocument): TImgTextObject;
(* UTF-16 text with #13 paragraph ends <-> a macro string with line feeds *)
function TextToParam(const S: UnicodeString): string;
function ParamToText(const S: string): UnicodeString;

implementation

uses
  ImgFile, ImgTextWarp, ImgTextGeom, ImgTextShape;

const
  AlignChoices = 'left|right|center|justify-left|justify-right|justify-center|justify-all';
  AAChoices = 'none|sharp|crisp|strong|smooth';
  CapsChoices = 'normal|small-caps|all-caps';

function TextToParam(const S: UnicodeString): string;
var
  I: Integer;
  U: UnicodeString;
begin
  U := S;
  for I := 1 to Length(U) do
    if U[I] = #13 then U[I] := #10;
  Result := TxStr(U);
end;

function ParamToText(const S: string): UnicodeString;
begin
  Result := TxUni(S);
end;

function ActiveTextObject(Doc: TImgDocument): TImgTextObject;
var
  O: TImgObject;
begin
  O := Doc.ActiveLayer;
  if not (O is TImgTextObject) then raise EMacroError.Create('The active object is not a text object');
  Result := TImgTextObject(O);
end;

procedure CheckEditable(T: TImgTextObject);
begin
  if T.Locked then raise EMacroError.Create('The text object is locked');
  (* textplus: warped text is drawn here too, so it can be edited *)
end;

procedure TextApplyWarp(M: TTxModel; P: TMacroParams);
var
  St: TTxWarpStyle;
begin
  St := TxWarpStyleFromName(P.Str('style', 'none'));
  M.SetWarp(St, P.Float('bend', 50), P.Float('horizontal', 0), P.Float('vertical', 0),
    SameText(P.Str('orientation', 'horizontal'), 'vertical'));
end;

procedure TextWarpParams(M: TTxModel; P: TMacroParams);
begin
  P.SetStr('style', TxWarpNames[M.WarpStyleId]);
  P.SetFloat('bend', M.WarpBend);
  P.SetFloat('horizontal', M.WarpHDist);
  P.SetFloat('vertical', M.WarpVDist);
  if M.WarpVertical then P.SetStr('orientation', 'vertical')
  else P.SetStr('orientation', 'horizontal');
end;

procedure TextApplyReplace(M: TTxModel; P: TMacroParams);
var
  St, Ln: Integer;
begin
  St := P.Int('start', 0);
  Ln := P.Int('length', -1);
  M.ReplaceRange(St, Ln, ParamToText(P.Str('text', '')));
end;

procedure TextApplySet(M: TTxModel; P: TMacroParams);
var
  St, Ln: Integer;
  S: TTxStyle;
  F: TTxStyleFields;
  Pa: TTxPara;
  PF: TTxParaFields;
  W, H, V: Double;
begin
  M.Normalize;
  St := P.Int('start', 0);
  Ln := P.Int('length', -1);
  if St < 0 then St := 0;
  if St > M.Len then St := M.Len;
  if (Ln < 0) or (St + Ln > M.Len) then Ln := M.Len - St;
  S := DefaultTxStyle;
  F := [];
  if P.Has('font') then
  begin
    S.Family := P.Str('font');
    S.PsName := '';
    Include(F, sfFamily);
  end;
  if P.Has('bold') then
  begin
    S.Bold := P.Bool('bold');
    Include(F, sfBold);
  end;
  if P.Has('italic') then
  begin
    S.Italic := P.Bool('italic');
    Include(F, sfItalic);
  end;
  if P.Has('size') then
  begin
    S.Size := P.Float('size');
    Include(F, sfSize);
  end;
  if P.Has('color') then
  begin
    S.Color := P.Color('color');
    Include(F, sfColor);
  end;
  if P.Has('tracking') then
  begin
    S.Tracking := P.Int('tracking');
    Include(F, sfTracking);
  end;
  if P.Has('leading') then
  begin
    V := P.Float('leading');
    S.AutoLeading := V <= 0;
    if V > 0 then S.Leading := V else S.Leading := 0;
    Include(F, sfLeading);
  end;
  if P.Has('baseline') then
  begin
    S.BaselineShift := P.Float('baseline');
    Include(F, sfBaseline);
  end;
  if P.Has('underline') then
  begin
    S.Underline := P.Bool('underline');
    Include(F, sfUnderline);
  end;
  if P.Has('strike') then
  begin
    S.Strike := P.Bool('strike');
    Include(F, sfStrike);
  end;
  if P.Has('caps') then
  begin
    S.Caps := TxCapsFromName(P.Str('caps'), tcNormal);
    Include(F, sfCaps);
  end;
  if P.Has('hscale') then
  begin
    S.HScale := P.Float('hscale');
    Include(F, sfHScale);
  end;
  if P.Has('vscale') then
  begin
    S.VScale := P.Float('vscale');
    Include(F, sfVScale);
  end;
  if P.Has('kerning') then
  begin
    S.KernMode := TxKernFromName(P.Str('kerning'), tkMetrics);
    Include(F, sfKernMode);
  end;
  if P.Has('kern') then
  begin
    S.Kern := P.Int('kern');
    Include(F, sfKern);
  end;
  (* text15: ligatures; one given keeps the other from the text *)
  if P.Has('ligatures') or P.Has('dligatures') then
  begin
    S.Ligatures := M.TypingStyleAt(St).Ligatures;
    S.DLigatures := M.TypingStyleAt(St).DLigatures;
    if St < M.Len then
    begin
      S.Ligatures := M.StyleAt(St).Ligatures;
      S.DLigatures := M.StyleAt(St).DLigatures;
    end;
    if P.Has('ligatures') then S.Ligatures := P.Bool('ligatures');
    if P.Has('dligatures') then S.DLigatures := P.Bool('dligatures');
    Include(F, sfLigatures);
  end;
  (* text16: the language (a BCP 47 code 'sr' or an OpenType tag 'SRB';
     '' = the font's default) *)
  if P.Has('lang') then
  begin
    S.Lang := TxsOtLangTag(P.Str('lang'));
    Include(F, sfLang);
  end;
  if F <> [] then
  begin
    if M.Len = 0 then M.SetStyle(0, 0, S, F)
    else if Ln > 0 then M.SetStyle(St, Ln, S, F);
  end;
  Pa := DefaultTxPara;
  PF := [];
  if P.Has('align') then
  begin
    Pa.Align := TxJustifyFromName(P.Str('align'), tjLeft);
    Include(PF, pfAlign);
  end;
  if P.Has('first-indent') then
  begin
    Pa.FirstIndent := P.Float('first-indent');
    Include(PF, pfFirstIndent);
  end;
  if P.Has('start-indent') then
  begin
    Pa.StartIndent := P.Float('start-indent');
    Include(PF, pfStartIndent);
  end;
  if P.Has('end-indent') then
  begin
    Pa.EndIndent := P.Float('end-indent');
    Include(PF, pfEndIndent);
  end;
  if P.Has('space-before') then
  begin
    Pa.SpaceBefore := P.Float('space-before');
    Include(PF, pfSpaceBefore);
  end;
  if P.Has('space-after') then
  begin
    Pa.SpaceAfter := P.Float('space-after');
    Include(PF, pfSpaceAfter);
  end;
  if P.Has('auto-leading') then
  begin
    Pa.AutoLeadFactor := P.Float('auto-leading');
    Include(PF, pfAutoLead);
  end;
  if PF <> [] then M.SetPara(St, Ln, Pa, PF);
  if P.Has('antialias') then M.AntiAlias := TxAntiAliasFromName(P.Str('antialias'), taSmooth);
  if P.Has('kind') then
  begin
    if SameText(P.Str('kind'), 'box') and not M.IsBox then
    begin
      M.IsBox := True;
      M.BoxL := 0;
      M.BoxT := 0;
      M.BoxR := 200;
      M.BoxB := 100;
    end
    else if SameText(P.Str('kind'), 'point') then M.IsBox := False;
  end;
  if M.IsBox then
  begin
    W := M.BoxR - M.BoxL;
    H := M.BoxB - M.BoxT;
    if P.Has('box-width') then W := Max(1, P.Float('box-width'));
    if P.Has('box-height') then H := Max(1, P.Float('box-height'));
    M.BoxR := M.BoxL + W;
    M.BoxB := M.BoxT + H;
  end;
  M.Normalize;
end;

(* ---------------- commands ---------------- *)

procedure ExecCreate(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TTxStyle;
  M: TTxModel;
  T: TImgTextObject;
  Txt: UnicodeString;
  Nm: string;
  V: Double;
begin
  S := DefaultTxStyle;
  S.Family := P.Str('font', 'Arial');
  S.Size := P.Float('size', 24);
  S.Bold := P.Bool('bold');
  S.Italic := P.Bool('italic');
  S.Color := P.Color('color', MakePixel(0, 0, 0, 255));
  S.Tracking := P.Int('tracking', 0);
  V := P.Float('leading', 0);
  S.AutoLeading := V <= 0;
  if V > 0 then S.Leading := V;
  Txt := ParamToText(P.Str('text', ''));
  if P.Float('box-width', 0) > 0 then
    M := NewBoxTextModel(Txt, S, P.Float('x'), P.Float('y'), P.Float('box-width'),
      Max(1, P.Float('box-height', 0)))
  else
    M := NewPointTextModel(Txt, S, P.Float('x'), P.Float('y'));
  M.Paras[0].Align := TxJustifyFromName(P.Str('align', 'left'), tjLeft);
  M.AntiAlias := TxAntiAliasFromName(P.Str('antialias', 'smooth'), taSmooth);
  M.Normalize;
  if P.Has('name') and (P.Str('name') <> '') then Nm := P.Str('name')
  else
  begin
    Nm := Trim(TextToParam(Txt));
    if Pos(#10, Nm) > 0 then Nm := Copy(Nm, 1, Pos(#10, Nm) - 1);
    Nm := 'Text: ' + Copy(Nm, 1, 24);
  end;
  T := TImgTextObject.CreateText(Nm, M);
  T.Render;
  Doc.AddObject(T); (* above the active object, and made active *)
  if Doc.IsHiBit then Doc.SyncHi;
end;

procedure RenderEdited(Doc: TImgDocument; T: TImgTextObject);
begin
  T.Render;
  if Doc.IsHiBit then Doc.SyncHi;
end;

procedure ExecReplace(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  T: TImgTextObject;
begin
  T := ActiveTextObject(Doc);
  CheckEditable(T);
  T.SyncPosition;
  TextApplyReplace(T.Model, P);
  RenderEdited(Doc, T);
end;

procedure ExecSet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  T: TImgTextObject;
begin
  T := ActiveTextObject(Doc);
  CheckEditable(T);
  T.SyncPosition;
  TextApplySet(T.Model, P);
  RenderEdited(Doc, T);
end;

procedure ExecModel(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  T: TImgTextObject;
  M: TTxModel;
begin
  T := ActiveTextObject(Doc);
  CheckEditable(T);
  M := TTxModel.Create;
  try
    if not M.FromText(StringReplace(P.Str('data', ''), '|', #10, [rfReplaceAll])) then
      raise EMacroError.Create('text.model: the data is not a text model');
    T.SyncPosition;
    T.Model.Assign(M);
  finally
    M.Free;
  end;
  RenderEdited(Doc, T);
end;

procedure ExecTransform(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  T: TImgTextObject;
  M: TTxModel;
begin
  T := ActiveTextObject(Doc);
  if T.Locked then raise EMacroError.Create('The text object is locked');
  T.SyncPosition;
  M := T.Model;
  M.XX := P.Float('xx', 1);
  M.XY := P.Float('xy', 0);
  M.YX := P.Float('yx', 0);
  M.YY := P.Float('yy', 1);
  M.TX := P.Float('tx', M.TX);
  M.TY := P.Float('ty', M.TY);
  if Abs(M.XX * M.YY - M.XY * M.YX) < 1E-9 then
    raise EMacroError.Create('text.transform: the transform collapses the text');
  RenderEdited(Doc, T);
end;

procedure ExecWarp(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  T: TImgTextObject;
begin
  T := ActiveTextObject(Doc);
  CheckEditable(T);
  T.SyncPosition;
  TextApplyWarp(T.Model, P);
  RenderEdited(Doc, T);
end;

procedure ExecToPixels(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  ActiveTextObject(Doc);
  ConvertTextToPixels(Doc, Doc.ActiveIndex);
end;

(* ---------------- edit sessions -> commands ---------------- *)

procedure StyleParams(const S: TTxStyle; F: TTxStyleFields; P: TMacroParams);
begin
  if sfFamily in F then P.SetStr('font', S.Family);
  if sfBold in F then P.SetBool('bold', S.Bold);
  if sfItalic in F then P.SetBool('italic', S.Italic);
  if sfSize in F then P.SetFloat('size', S.Size);
  if sfColor in F then P.SetColor('color', S.Color);
  if sfTracking in F then P.SetInt('tracking', S.Tracking);
  if sfLeading in F then
  begin
    if S.AutoLeading then P.SetFloat('leading', 0) else P.SetFloat('leading', S.Leading);
  end;
  if sfBaseline in F then P.SetFloat('baseline', S.BaselineShift);
  if sfUnderline in F then P.SetBool('underline', S.Underline);
  if sfStrike in F then P.SetBool('strike', S.Strike);
  if sfCaps in F then P.SetStr('caps', TxCapsNames[S.Caps]);
  if sfHScale in F then P.SetFloat('hscale', S.HScale);
  if sfVScale in F then P.SetFloat('vscale', S.VScale);
  if sfKernMode in F then P.SetStr('kerning', TxKernNames[S.KernMode]);
  if sfKern in F then P.SetInt('kern', S.Kern);
  (* text15 *)
  if sfLigatures in F then
  begin
    P.SetBool('ligatures', S.Ligatures);
    P.SetBool('dligatures', S.DLigatures);
  end;
  if sfLang in F then P.SetStr('lang', Trim(S.Lang)); (* text16 *)
end;

procedure ParaParams(const A: TTxPara; F: TTxParaFields; P: TMacroParams);
begin
  if pfAlign in F then P.SetStr('align', TxJustifyNames[A.Align]);
  if pfFirstIndent in F then P.SetFloat('first-indent', A.FirstIndent);
  if pfStartIndent in F then P.SetFloat('start-indent', A.StartIndent);
  if pfEndIndent in F then P.SetFloat('end-indent', A.EndIndent);
  if pfSpaceBefore in F then P.SetFloat('space-before', A.SpaceBefore);
  if pfSpaceAfter in F then P.SetFloat('space-after', A.SpaceAfter);
  if pfAutoLead in F then P.SetFloat('auto-leading', A.AutoLeadFactor);
end;

procedure ApplyStep(M: TTxModel; St: TMacroStep);
var
  R: TMacroParams;
  Cmd: TMacroCommand;
begin
  Cmd := FindMacroCommand(St.CommandId);
  R := ResolveMacroParams(Cmd, St.Params);
  try
    if St.CommandId = TextCmdReplace then TextApplyReplace(M, R)
    else if St.CommandId = TextCmdSet then TextApplySet(M, R)
    else if St.CommandId = TextCmdModel then
      M.FromText(StringReplace(R.Str('data', ''), '|', #10, [rfReplaceAll]))
    else if St.CommandId = TextCmdWarp then TextApplyWarp(M, R);
  finally
    R.Free;
  end;
end;

procedure TextEditSteps(Before, After: TTxModel; Steps: TMacro);
var
  A, B, W: TTxModel;
  LA, LB, Pre, Suf, I, J, K, First: Integer;
  P: TMacroParams;
  F, F2: TTxStyleFields;
  PF, PF2: TTxParaFields;
  SA, SW: TTxStyle;
  S0, S1, E0, E1: Integer;
  Local: TMacro;
  Ok: Boolean;
  Data: string;
begin
  A := After.Clone;
  B := Before.Clone;
  W := Before.Clone;
  Local := TMacro.Create;
  P := TMacroParams.Create;
  try
    A.Normalize;
    B.Normalize;
    W.Normalize;
    (* 1. the text *)
    if A.Text <> B.Text then
    begin
      LA := Length(A.Text);
      LB := Length(B.Text);
      Pre := 0;
      while (Pre < LA) and (Pre < LB) and (A.Text[Pre + 1] = B.Text[Pre + 1]) do Inc(Pre);
      Suf := 0;
      while (Suf < LA - Pre) and (Suf < LB - Pre) and (A.Text[LA - Suf] = B.Text[LB - Suf]) do Inc(Suf);
      P.Clear;
      P.SetInt('start', Pre);
      P.SetInt('length', LB - Pre - Suf);
      P.SetStr('text', TextToParam(Copy(A.Text, Pre + 1, LA - Pre - Suf)));
      Local.Add(TextCmdReplace, P);
      ApplyStep(W, Local[Local.Count - 1]);
    end;
    (* 2. character styles: ranges with the same target style and the
       same changed fields *)
    if A.Len = 0 then
    begin
      F := TxStyleDiff(W.Runs[0].Style, A.Runs[0].Style);
      if F <> [] then
      begin
        P.Clear;
        StyleParams(A.Runs[0].Style, F, P);
        Local.Add(TextCmdSet, P);
      end;
    end
    else
    begin
      I := 0;
      while I < A.Len do
      begin
        SA := A.StyleAt(I);
        SW := W.StyleAt(I);
        F := TxStyleDiff(SW, SA);
        if F = [] then
        begin
          Inc(I);
          Continue;
        end;
        First := I;
        J := I + 1;
        while J < A.Len do
        begin
          F2 := TxStyleDiff(W.StyleAt(J), A.StyleAt(J));
          if (F2 <> F) or not TxStyleEqual(A.StyleAt(J), SA) then Break;
          Inc(J);
        end;
        P.Clear;
        P.SetInt('start', First);
        P.SetInt('length', J - First);
        StyleParams(SA, F, P);
        Local.Add(TextCmdSet, P);
        I := J;
      end;
    end;
    (* 3. paragraphs *)
    K := 0;
    while K < A.ParaCount do
    begin
      PF := TxParaDiff(W.Paras[Min(K, High(W.Paras))], A.Paras[K]);
      if PF = [] then
      begin
        Inc(K);
        Continue;
      end;
      J := K + 1;
      while J < A.ParaCount do
      begin
        PF2 := TxParaDiff(W.Paras[Min(J, High(W.Paras))], A.Paras[J]);
        if (PF2 <> PF) or not TxParaEqual(A.Paras[J], A.Paras[K]) then Break;
        Inc(J);
      end;
      A.ParaRange(K, S0, S1);
      A.ParaRange(J - 1, E0, E1);
      P.Clear;
      P.SetInt('start', S0);
      P.SetInt('length', Max(0, E1 - S0));
      ParaParams(A.Paras[K], PF, P);
      Local.Add(TextCmdSet, P);
      K := J;
    end;
    (* 4. the object *)
    P.Clear;
    if A.AntiAlias <> W.AntiAlias then P.SetStr('antialias', TxAntiAliasNames[A.AntiAlias]);
    if A.IsBox <> W.IsBox then
    begin
      if A.IsBox then P.SetStr('kind', 'box') else P.SetStr('kind', 'point');
    end;
    if A.IsBox and ((Abs((A.BoxR - A.BoxL) - (W.BoxR - W.BoxL)) > 1e-6) or
      (Abs((A.BoxB - A.BoxT) - (W.BoxB - W.BoxT)) > 1e-6) or (A.IsBox <> W.IsBox)) then
    begin
      P.SetFloat('box-width', A.BoxR - A.BoxL);
      P.SetFloat('box-height', A.BoxB - A.BoxT);
    end;
    if P.Count > 0 then Local.Add(TextCmdSet, P);
    (* textplus: the warp *)
    if (A.WarpStyleId <> W.WarpStyleId) or (A.Warped and ((Abs(A.WarpBend - W.WarpBend) > 1e-9) or
      (Abs(A.WarpHDist - W.WarpHDist) > 1e-9) or (Abs(A.WarpVDist - W.WarpVDist) > 1e-9) or
      (A.WarpVertical <> W.WarpVertical))) then
    begin
      P.Clear;
      TextWarpParams(A, P);
      Local.Add(TextCmdWarp, P);
    end;
    (* check: replay on Before *)
    W.Assign(B);
    for I := 0 to Local.Count - 1 do ApplyStep(W, Local[I]);
    Ok := W.SameAs(A);
    if not Ok then
    begin
      Local.Clear;
      Data := StringReplace(A.ToText, #10, '|', [rfReplaceAll]);
      P.Clear;
      P.SetStr('data', Data);
      Local.Add(TextCmdModel, P);
    end;
    for I := 0 to Local.Count - 1 do Steps.Add(Local[I].Clone);
  finally
    P.Free;
    Local.Free;
    A.Free;
    B.Free;
    W.Free;
  end;
end;

procedure TextCreateParams(M: TTxModel; P: TMacroParams);
var
  S: TTxStyle;
begin
  S := M.StyleAt(0);
  P.SetFloat('x', M.TX);
  P.SetFloat('y', M.TY);
  P.SetStr('text', TextToParam(M.Text));
  P.SetStr('font', S.Family);
  P.SetFloat('size', S.Size);
  P.SetBool('bold', S.Bold);
  P.SetBool('italic', S.Italic);
  P.SetColor('color', S.Color);
  P.SetStr('align', TxJustifyNames[M.Paras[0].Align]);
  if S.Tracking <> 0 then P.SetInt('tracking', S.Tracking);
  if not S.AutoLeading then P.SetFloat('leading', S.Leading);
  P.SetStr('antialias', TxAntiAliasNames[M.AntiAlias]);
  if M.IsBox then
  begin
    P.SetFloat('box-width', M.BoxR - M.BoxL);
    P.SetFloat('box-height', M.BoxB - M.BoxT);
  end;
end;

procedure RegisterTextCommands;
const
  Big = 1E6;
begin
  RegisterMacroCommand(TextCmdCreate, 'Create Text', 'Text',
    [MPFloat('x', 'X', 0, -Big, Big), MPFloat('y', 'Y', 0, -Big, Big),
     MPStr('text', 'Text', 'Text'),
     MPStr('font', 'Font', 'Arial'), MPFloat('size', 'Size', 24, 0.5, 5000),
     MPBool('bold', 'Bold', False), MPBool('italic', 'Italic', False),
     MPColor('color', 'Colour', MakePixel(0, 0, 0, 255)),
     MPStr('align', 'Alignment', 'left', AlignChoices),
     MPInt('tracking', 'Tracking', 0, -1000, 10000),
     MPFloat('leading', 'Leading (0 = auto)', 0, 0, 10000),
     MPStr('antialias', 'Anti-aliasing', 'smooth', AAChoices),
     MPFloat('box-width', 'Box width (0 = point text)', 0, 0, Big),
     MPFloat('box-height', 'Box height', 0, 0, Big),
     MPOptional(MPStr('name', 'Name', ''))],
    ExecCreate);
  RegisterMacroCommand(TextCmdReplace, 'Replace Text', 'Text',
    [MPInt('start', 'Start', 0, 0, MaxInt), MPInt('length', 'Length (-1 = to the end)', -1, -1, MaxInt),
     MPStr('text', 'Text', '')],
    ExecReplace);
  RegisterMacroCommand(TextCmdSet, 'Text Settings', 'Text',
    [MPInt('start', 'Start', 0, 0, MaxInt), MPInt('length', 'Length (-1 = to the end)', -1, -1, MaxInt),
     MPOptional(MPStr('font', 'Font', 'Arial')),
     MPOptional(MPFloat('size', 'Size', 24, 0.5, 5000)),
     MPOptional(MPBool('bold', 'Bold', False)),
     MPOptional(MPBool('italic', 'Italic', False)),
     MPOptional(MPColor('color', 'Colour', MakePixel(0, 0, 0, 255))),
     MPOptional(MPInt('tracking', 'Tracking', 0, -1000, 10000)),
     MPOptional(MPFloat('leading', 'Leading (0 = auto)', 0, 0, 10000)),
     MPOptional(MPFloat('baseline', 'Baseline shift', 0, -5000, 5000)),
     MPOptional(MPBool('underline', 'Underline', False)),
     MPOptional(MPBool('strike', 'Strikethrough', False)),
     MPOptional(MPStr('caps', 'Caps', 'normal', CapsChoices)),
     MPOptional(MPFloat('hscale', 'Horizontal scale', 1, 0.01, 100)),
     MPOptional(MPFloat('vscale', 'Vertical scale', 1, 0.01, 100)),
     MPOptional(MPStr('kerning', 'Kerning', 'metrics', 'metrics|optical|none')),
     MPOptional(MPInt('kern', 'Manual kerning (1/1000 em)', 0, -1000, 10000)),
     MPOptional(MPBool('ligatures', 'Ligatures', True)), (* text15 *)
     MPOptional(MPBool('dligatures', 'Discretionary ligatures', False)),
     MPOptional(MPStr('lang', 'Language', '')), (* text16 *)
     MPOptional(MPStr('align', 'Alignment', 'left', AlignChoices)),
     MPOptional(MPFloat('first-indent', 'First-line indent', 0, -Big, Big)),
     MPOptional(MPFloat('start-indent', 'Start indent', 0, -Big, Big)),
     MPOptional(MPFloat('end-indent', 'End indent', 0, -Big, Big)),
     MPOptional(MPFloat('space-before', 'Space before', 0, -Big, Big)),
     MPOptional(MPFloat('space-after', 'Space after', 0, -Big, Big)),
     MPOptional(MPFloat('auto-leading', 'Auto leading', 1.2, 0.1, 10)),
     MPOptional(MPStr('antialias', 'Anti-aliasing', 'smooth', AAChoices)),
     MPOptional(MPStr('kind', 'Kind', 'point', 'point|box')),
     MPOptional(MPFloat('box-width', 'Box width', 200, 1, Big)),
     MPOptional(MPFloat('box-height', 'Box height', 100, 1, Big))],
    ExecSet);
  RegisterMacroCommand(TextCmdModel, 'Text (All Settings)', 'Text',
    [MPStr('data', 'Model', '')], ExecModel);
  RegisterMacroCommand(TextCmdToPixels, 'Convert Text to Pixels', 'Text', [], ExecToPixels);
  (* ---- textplus ---- *)
  RegisterMacroCommand(TextCmdTransform, 'Transform Text', 'Text',
    [MPFloat('xx', 'xx', 1, -Big, Big), MPFloat('xy', 'xy', 0, -Big, Big),
     MPFloat('yx', 'yx', 0, -Big, Big), MPFloat('yy', 'yy', 1, -Big, Big),
     MPFloat('tx', 'tx', 0, -Big, Big), MPFloat('ty', 'ty', 0, -Big, Big)], ExecTransform);
  RegisterMacroCommand(TextCmdWarp, 'Warp Text', 'Text',
    [MPStr('style', 'Style', 'arc', TxWarpChoices),
     MPFloat('bend', 'Bend (%)', 50, -100, 100),
     MPFloat('horizontal', 'Horizontal distortion (%)', 0, -100, 100),
     MPFloat('vertical', 'Vertical distortion (%)', 0, -100, 100),
     MPStr('orientation', 'Orientation', 'horizontal', 'horizontal|vertical')], ExecWarp);
  (* ---- end textplus ---- *)
end;

initialization
  RegisterTextCommands;
end.
