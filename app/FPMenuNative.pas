unit FPMenuNative;

(*
  FMXPaint - the native menu bar's greyed items (chat21).

  FMX on Windows builds the window's native menu (HMENU) from the
  TMainMenu, but a TMenuItem with Enabled = False does not come out
  greyed: the native item keeps its normal look (under Wine every item
  looked enabled, Redo with nothing to redo, Cut / Copy without a
  selection), while FMX itself ignores the click. MenuSyncGrey walks the
  native menu next to the FMX items (each native item is matched to the
  next FMX item with its caption; separators match separators) and
  sets MF_GRAYED where the FMX item is disabled, and
  clears it where it is enabled. Cheap (no rebuild: EnableMenuItem only
  where the state differs), so it runs after every command-state update,
  after each native rebuild and whenever a menu opens (WM_INITMENUPOPUP,
  through a window subclass), so a rebuild made anywhere is caught.

  On Linux (FMXLinux) the menu bar is GTK, and the native items are never
  made insensitive at all: the same walk runs over the GTK menu bar's
  items (GtkMenuItem labels against the FMX captions) and sets
  gtk_widget_set_sensitive to match. GTK is reached with dlopen (it is
  already loaded by FMXLinux); without it this does nothing.

  FMXPAINT_MENUDIAG=1 writes the states found to <TEMP>/fmxpaint-menu.log.
  Elsewhere than Windows and Linux this does nothing.
*)

interface

uses
  FMX.Forms, FMX.Menus;

procedure MenuSyncGrey(Form: TCommonCustomForm; Menu: TMainMenu);

implementation

{$IF DEFINED(MSWINDOWS)}
uses
  Winapi.Windows, Winapi.Messages, Winapi.CommCtrl, System.SysUtils, System.Classes,
  System.IOUtils, FMX.Types, FMX.Platform.Win;

var
  GDiag: Integer = -1;
  GLog: TStringList = nil;
  GForm: TCommonCustomForm = nil;
  GMenu: TMainMenu = nil;
  GHooked: HWND = 0;
  GBarChanged: Boolean = False;

(* 'Cu&t'#9'Ctrl+X' -> 'Cut' *)
function Plain(const S: string): string;
var
  P: Integer;
begin
  Result := S;
  P := Pos(#9, Result);
  if P > 0 then Result := Copy(Result, 1, P - 1);
  Result := Trim(StringReplace(Result, '&', '', [rfReplaceAll]));
end;

(* the FMX menu items under Parent, in order *)
function ChildItems(Parent: TFmxObject): TArray<TMenuItem>;
var
  K: Integer;
begin
  (* a TMenuItem keeps its items under a TMenuItemContent child *)
  if Parent is TMainMenu then
  begin
    SetLength(Result, TMainMenu(Parent).ItemsCount);
    for K := 0 to High(Result) do Result[K] := TMenuItem(TMainMenu(Parent).Items[K]);
  end
  else
  begin
    SetLength(Result, TMenuItem(Parent).ItemsCount);
    for K := 0 to High(Result) do Result[K] := TMenuItem(Parent).Items[K];
  end;
end;

procedure SyncLevel(M: HMENU; Parent: TFmxObject; const Path: string; Depth: Integer);
var
  N, I, J, K, Start: Integer;
  Buf: array[0..255] of Char;
  St: UINT;
  NText: string;
  Items: TArray<TMenuItem>;
  It: TMenuItem;
  Sep, Want: Boolean;
  Sub: HMENU;

  function Matches(C: TMenuItem): Boolean;
  begin
    if Sep then Result := C.Text = '-'
    else Result := (C.Text <> '-') and (Plain(C.Text) = NText);
  end;

begin
  if (M = 0) or (Depth > 8) then Exit;
  N := GetMenuItemCount(M);
  if N <= 0 then Exit;
  Items := ChildItems(Parent);
  J := 0;
  for I := 0 to N - 1 do
  begin
    St := GetMenuState(M, I, MF_BYPOSITION);
    if St = $FFFFFFFF then Continue;
    (* a submenu's item count is in the high byte, over MF_SEPARATOR *)
    if (St and MF_POPUP) <> 0 then St := St and $FF;
    Sep := (St and MF_SEPARATOR) <> 0;
    FillChar(Buf, SizeOf(Buf), 0);
    GetMenuString(M, I, Buf, Length(Buf) - 1, MF_BYPOSITION);
    NText := Plain(string(Buf));
    (* the FMX item this native one stands for: the next one with its
       caption, from where the last match was *)
    It := nil;
    Start := J;
    for K := 0 to High(Items) do
    begin
      J := (Start + K) mod Length(Items);
      if Matches(Items[J]) then
      begin
        It := Items[J];
        Break;
      end;
    end;
    if It = nil then
    begin
      J := Start;
      if GLog <> nil then GLog.Add(Path + ' / "' + NText + '": no FMX item');
      Continue;
    end;
    J := (J + 1) mod Length(Items);
    if Sep then Continue;
    Want := not It.Enabled;
    if GLog <> nil then
      GLog.Add(Format('%s / %s  fmx.enabled=%d native=$%.2x', [Path, NText, Ord(It.Enabled), St and $FF]));
    if Want <> ((St and MF_GRAYED) <> 0) then
    begin
      if Want then EnableMenuItem(M, I, MF_BYPOSITION or MF_GRAYED)
      else EnableMenuItem(M, I, MF_BYPOSITION or MF_ENABLED);
      if Depth = 0 then GBarChanged := True;
    end;
    Sub := GetSubMenu(M, I);
    if Sub <> 0 then SyncLevel(Sub, It, Path + ' / ' + NText, Depth + 1);
  end;
end;

procedure DoSync(W: HWND; Menu: TMainMenu); forward;

function MenuSubclass(Wnd: HWND; Msg: UINT; WParam: WPARAM; LParam: LPARAM;
  IdSubclass: UINT_PTR; RefData: DWORD_PTR): LRESULT; stdcall;
begin
  Result := DefSubclassProc(Wnd, Msg, WParam, LParam);
  if (Msg = WM_INITMENUPOPUP) and (GMenu <> nil) and (GMenu.Parent <> nil) then
  try
    DoSync(Wnd, GMenu);
  except
    (* never out of a window procedure *)
  end
  else if Msg = WM_NCDESTROY then
  begin
    RemoveWindowSubclass(Wnd, @MenuSubclass, 1);
    if GHooked = Wnd then GHooked := 0;
  end;
end;

procedure MenuSyncGrey(Form: TCommonCustomForm; Menu: TMainMenu);
var
  W: HWND;
begin
  if (Form = nil) or (Menu = nil) or (Menu.Parent = nil) then Exit;
  if Form.Handle = nil then Exit;
  W := FormToHWND(Form);
  if W = 0 then Exit;
  GForm := Form;
  GMenu := Menu;
  if GHooked <> W then
  begin
    if SetWindowSubclass(W, @MenuSubclass, 1, 0) then GHooked := W;
  end;
  DoSync(W, Menu);
end;

procedure DoSync(W: HWND; Menu: TMainMenu);
var
  F: string;
begin
  if GDiag < 0 then GDiag := Ord(GetEnvironmentVariable('FMXPAINT_MENUDIAG') = '1');
  if GDiag = 1 then GLog := TStringList.Create;
  try
    GBarChanged := False;
    SyncLevel(GetMenu(W), Menu, '', 0);
    (* the bar itself is redrawn on request; submenus are drawn when opened *)
    if GBarChanged then DrawMenuBar(W);
    if GLog <> nil then
    begin
      F := TPath.Combine(TPath.GetTempPath, 'fmxpaint-menu.log');
      GLog.Add('----');
      if FileExists(F) then GLog.Text := TFile.ReadAllText(F) + GLog.Text;
      GLog.SaveToFile(F);
    end;
  finally
    FreeAndNil(GLog);
  end;
end;
{$ELSEIF DEFINED(LINUX)}
uses
  System.SysUtils, System.Classes, System.IOUtils, FMX.Types, Posix.Dlfcn;

type
  PGList = ^TGList;
  TGList = record
    Data: Pointer;
    Next, Prev: PGList;
  end;
  TGType = NativeUInt;
  TFnList0 = function: PGList; cdecl;
  TFnList1 = function(W: Pointer): PGList; cdecl;
  TFnFree = procedure(L: PGList); cdecl;
  TFnPtr1 = function(W: Pointer): Pointer; cdecl;
  TFnLabel = function(W: Pointer): PAnsiChar; cdecl;
  TFnBool1 = function(W: Pointer): Integer; cdecl;
  TFnSetBool = procedure(W: Pointer; B: Integer); cdecl;
  TFnType = function: TGType; cdecl;
  TFnIsA = function(W: Pointer; T: TGType): Integer; cdecl;

var
  GTried: Boolean = False;
  GOk: Boolean = False;
  GDiag: Integer = -1;
  GLog: TStringList = nil;
  ListToplevels: TFnList0;
  ContainerChildren: TFnList1;
  ListFree: TFnFree;
  ItemSubmenu: TFnPtr1;
  ItemLabel: TFnLabel;
  GetSensitive: TFnBool1;
  SetSensitive: TFnSetBool;
  IsA: TFnIsA;
  TMenuBar, TContainer, TMenuItemT, TSeparator: TGType;

function Sym(H: NativeUInt; const Name: string): Pointer;
var
  M: TMarshaller;
begin
  Result := dlsym(H, MarshaledAString(M.AsAnsi(Name).ToPointer));
end;

function LoadGtk: Boolean;
var
  H: NativeUInt;
  M: TMarshaller;
  F: TFnType;
begin
  if GTried then Exit(GOk);
  GTried := True;
  (* already loaded by FMXLinux: this only finds it *)
  H := dlopen(MarshaledAString(M.AsAnsi('libgtk-3.so.0').ToPointer), RTLD_LAZY);
  if H = 0 then Exit(False);
  @ListToplevels := Sym(H, 'gtk_window_list_toplevels');
  @ContainerChildren := Sym(H, 'gtk_container_get_children');
  @ListFree := Sym(H, 'g_list_free');
  @ItemSubmenu := Sym(H, 'gtk_menu_item_get_submenu');
  @ItemLabel := Sym(H, 'gtk_menu_item_get_label');
  @GetSensitive := Sym(H, 'gtk_widget_get_sensitive');
  @SetSensitive := Sym(H, 'gtk_widget_set_sensitive');
  @IsA := Sym(H, 'g_type_check_instance_is_a');
  if not Assigned(ListToplevels) or not Assigned(ContainerChildren) or not Assigned(ListFree) or
    not Assigned(ItemSubmenu) or not Assigned(ItemLabel) or not Assigned(GetSensitive) or
    not Assigned(SetSensitive) or not Assigned(IsA) then Exit(False);
  @F := Sym(H, 'gtk_menu_bar_get_type');
  if not Assigned(F) then Exit(False);
  TMenuBar := F();
  @F := Sym(H, 'gtk_container_get_type');
  if not Assigned(F) then Exit(False);
  TContainer := F();
  @F := Sym(H, 'gtk_menu_item_get_type');
  if not Assigned(F) then Exit(False);
  TMenuItemT := F();
  @F := Sym(H, 'gtk_separator_menu_item_get_type');
  if not Assigned(F) then Exit(False);
  TSeparator := F();
  GOk := True;
  Result := True;
end;

(* 'Cu&t' / '_Cut' -> 'Cut' *)
function Plain(const S: string): string;
var
  P: Integer;
begin
  Result := S;
  P := Pos(#9, Result);
  if P > 0 then Result := Copy(Result, 1, P - 1);
  Result := Trim(StringReplace(StringReplace(Result, '&', '', [rfReplaceAll]), '_', '', [rfReplaceAll]));
end;

function ChildItems(Parent: TFmxObject): TArray<TMenuItem>;
var
  K: Integer;
begin
  if Parent is TMainMenu then
  begin
    SetLength(Result, TMainMenu(Parent).ItemsCount);
    for K := 0 to High(Result) do Result[K] := TMenuItem(TMainMenu(Parent).Items[K]);
  end
  else
  begin
    SetLength(Result, TMenuItem(Parent).ItemsCount);
    for K := 0 to High(Result) do Result[K] := TMenuItem(Parent).Items[K];
  end;
end;

(* a GtkMenuBar under W (a toplevel window's widget tree) *)
function FindBar(W: Pointer; Depth: Integer): Pointer;
var
  L, P: PGList;
begin
  Result := nil;
  if (W = nil) or (Depth > 12) then Exit;
  if IsA(W, TMenuBar) <> 0 then Exit(W);
  if IsA(W, TContainer) = 0 then Exit;
  L := ContainerChildren(W);
  P := L;
  while (P <> nil) and (Result = nil) do
  begin
    Result := FindBar(P.Data, Depth + 1);
    P := P.Next;
  end;
  ListFree(L);
end;

procedure SyncLevel(Shell: Pointer; Parent: TFmxObject; const Path: string; Depth: Integer);
var
  L, P: PGList;
  W, Sub: Pointer;
  J, K, Start: Integer;
  Lb: PAnsiChar;
  NText: string;
  Items: TArray<TMenuItem>;
  It: TMenuItem;
  Sep, Want: Boolean;

  function Matches(C: TMenuItem): Boolean;
  begin
    if Sep then Result := C.Text = '-'
    else Result := (C.Text <> '-') and (Plain(C.Text) = NText);
  end;

begin
  if (Shell = nil) or (Depth > 8) or (IsA(Shell, TContainer) = 0) then Exit;
  Items := ChildItems(Parent);
  if Length(Items) = 0 then Exit;
  L := ContainerChildren(Shell);
  try
    J := 0;
    P := L;
    while P <> nil do
    begin
      W := P.Data;
      P := P.Next;
      if (W = nil) or (IsA(W, TMenuItemT) = 0) then Continue;
      Sep := IsA(W, TSeparator) <> 0;
      NText := '';
      if not Sep then
      begin
        Lb := ItemLabel(W);
        if Lb = nil then Continue;
        NText := Plain(UTF8ToString(Lb));
      end;
      It := nil;
      Start := J;
      for K := 0 to High(Items) do
      begin
        J := (Start + K) mod Length(Items);
        if Matches(Items[J]) then
        begin
          It := Items[J];
          Break;
        end;
      end;
      if It = nil then
      begin
        J := Start;
        if GLog <> nil then GLog.Add(Path + ' / "' + NText + '": no FMX item');
        Continue;
      end;
      J := (J + 1) mod Length(Items);
      if Sep then Continue;
      Want := It.Enabled;
      if GLog <> nil then
        GLog.Add(Format('%s / %s  fmx.enabled=%d gtk.sensitive=%d', [Path, NText, Ord(It.Enabled),
          GetSensitive(W)]));
      if Want <> (GetSensitive(W) <> 0) then SetSensitive(W, Ord(Want));
      Sub := ItemSubmenu(W);
      if Sub <> nil then SyncLevel(Sub, It, Path + ' / ' + NText, Depth + 1);
    end;
  finally
    ListFree(L);
  end;
end;

procedure MenuSyncGrey(Form: TCommonCustomForm; Menu: TMainMenu);
var
  L, P: PGList;
  Bar: Pointer;
  F: string;
begin
  if (Form = nil) or (Menu = nil) or (Menu.Parent = nil) or (Form.Handle = nil) then Exit;
  if not LoadGtk then Exit;
  if GDiag < 0 then GDiag := Ord(GetEnvironmentVariable('FMXPAINT_MENUDIAG') = '1');
  if GDiag = 1 then GLog := TStringList.Create;
  try
    (* the main window's menu bar (the other toplevels have none) *)
    Bar := nil;
    L := ListToplevels();
    P := L;
    while (P <> nil) and (Bar = nil) do
    begin
      Bar := FindBar(P.Data, 0);
      P := P.Next;
    end;
    ListFree(L);
    if Bar <> nil then SyncLevel(Bar, Menu, '', 0)
    else if GLog <> nil then GLog.Add('no GtkMenuBar');
    if GLog <> nil then
    begin
      F := TPath.Combine(TPath.GetTempPath, 'fmxpaint-menu.log');
      GLog.Add('----');
      if FileExists(F) then GLog.Text := TFile.ReadAllText(F) + GLog.Text;
      GLog.SaveToFile(F);
    end;
  finally
    FreeAndNil(GLog);
  end;
end;
{$ELSE}
procedure MenuSyncGrey(Form: TCommonCustomForm; Menu: TMainMenu);
begin
end;
{$ENDIF}

end.
