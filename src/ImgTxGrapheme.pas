unit ImgTxGrapheme;

(*
  FMXPaint - grapheme clusters and the marks of a text, for live text
  editing and layout (rtl14):

    - extended grapheme cluster boundaries, Unicode Standard Annex #29
      (Unicode 15.1, rules GB1 to GB999 including GB9c, the Indic conjunct
      rule, and GB11 for emoji ZWJ sequences): the caret steps by them
      and the selection snaps to them;
    - what Backspace deletes, as common editors (the browsers' text
      fields, Android, Windows) do: the last code point of the cluster
      before the caret (a combining mark goes on its own, a surrogate pair
      as one), except that an emoji sequence (ZWJ sequences, modifiers,
      variation sequences, keycaps, tag sequences), a pair of regional
      indicators (a flag) and CR LF go whole; Delete removes the whole
      cluster after the caret;
    - the marks: the general categories Mn, Me (non-spacing) and Mc
      (spacing) in every plane.

  The tables are data of the Unicode Character Database 15.1.0
  (GraphemeBreakProperty.txt, emoji-data.txt Extended_Pictographic,
  DerivedCoreProperties.txt InCB, and the general categories through
  Python's unicodedata), as ranges; Hangul syllables (LV / LVT) are
  computed. Unicode data is free to use under the Unicode licence
  (UNICODE-3.0).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

type
  TTxBoolArray = array of Boolean;

const
  (* Grapheme_Cluster_Break values *)
  gcOther = 0; gcCR = 1; gcLF = 2; gcControl = 3; gcExtend = 4; gcZWJ = 5; gcRI = 6; gcPrepend = 7;
  gcSpacingMark = 8; gcL = 9; gcV = 10; gcT = 11; gcLV = 12; gcLVT = 13;

(* the Grapheme_Cluster_Break of C *)
function TxGraphemeBreak(C: Cardinal): Integer;
function TxExtPict(C: Cardinal): Boolean;
(* 0 = none, 1 Linker, 2 Consonant, 3 Extend *)
function TxInCB(C: Cardinal): Integer;
(* 1 for a non-spacing or enclosing mark (Mn, Me), 2 for a spacing one
   (Mc), 0 otherwise *)
function TxMarkKind(C: Cardinal): Integer;
(* the code point at S[I] (1-based) and its length in units (1 or 2) *)
function TxCodeAt(const S: UnicodeString; I: Integer; out Units: Integer): Cardinal;
(* the boundary after the cluster that starts at the 0-based index I *)
function TxNextGrapheme(const S: UnicodeString; I: Integer): Integer;
(* the boundary before the 0-based index I (0 at the start) *)
function TxPrevGrapheme(const S: UnicodeString; I: Integer): Integer;
(* B[i] (0 .. Length(S)) = a cluster boundary before unit i *)
procedure TxGraphemeBounds(const S: UnicodeString; out B: TTxBoolArray);
(* the start of what Backspace at the caret I deletes *)
function TxBackspaceStart(const S: UnicodeString; I: Integer): Integer;
(* the end of what Delete at the caret I deletes *)
function TxDeleteEnd(const S: UnicodeString; I: Integer): Integer;

implementation

type
  TGcRange = record
    Lo, Hi: Cardinal;
    K: Byte;
  end;

const
  GcGraph: array[0..732] of TGcRange = (
    (Lo: $0; Hi: $9; K: 3), (Lo: $A; Hi: $A; K: 2), (Lo: $B; Hi: $C; K: 3), (Lo: $D; Hi: $D; K: 1),
    (Lo: $E; Hi: $1F; K: 3), (Lo: $7F; Hi: $9F; K: 3), (Lo: $A9; Hi: $A9; K: 16), (Lo: $AD; Hi: $AD; K: 3),
    (Lo: $AE; Hi: $AE; K: 16), (Lo: $300; Hi: $34E; K: 100), (Lo: $34F; Hi: $34F; K: 4),
    (Lo: $350; Hi: $36F; K: 100), (Lo: $483; Hi: $487; K: 100), (Lo: $488; Hi: $489; K: 4),
    (Lo: $591; Hi: $5BD; K: 100), (Lo: $5BF; Hi: $5BF; K: 100), (Lo: $5C1; Hi: $5C2; K: 100),
    (Lo: $5C4; Hi: $5C5; K: 100), (Lo: $5C7; Hi: $5C7; K: 100), (Lo: $600; Hi: $605; K: 7),
    (Lo: $610; Hi: $61A; K: 100), (Lo: $61C; Hi: $61C; K: 3), (Lo: $64B; Hi: $65F; K: 100),
    (Lo: $670; Hi: $670; K: 100), (Lo: $6D6; Hi: $6DC; K: 100), (Lo: $6DD; Hi: $6DD; K: 7),
    (Lo: $6DF; Hi: $6E4; K: 100), (Lo: $6E7; Hi: $6E8; K: 100), (Lo: $6EA; Hi: $6ED; K: 100),
    (Lo: $70F; Hi: $70F; K: 7), (Lo: $711; Hi: $711; K: 100), (Lo: $730; Hi: $74A; K: 100),
    (Lo: $7A6; Hi: $7B0; K: 4), (Lo: $7EB; Hi: $7F3; K: 100), (Lo: $7FD; Hi: $7FD; K: 100),
    (Lo: $816; Hi: $819; K: 100), (Lo: $81B; Hi: $823; K: 100), (Lo: $825; Hi: $827; K: 100),
    (Lo: $829; Hi: $82D; K: 100), (Lo: $859; Hi: $85B; K: 100), (Lo: $890; Hi: $891; K: 7),
    (Lo: $898; Hi: $89F; K: 100), (Lo: $8CA; Hi: $8E1; K: 100), (Lo: $8E2; Hi: $8E2; K: 7),
    (Lo: $8E3; Hi: $8FF; K: 100), (Lo: $900; Hi: $902; K: 4), (Lo: $903; Hi: $903; K: 8),
    (Lo: $915; Hi: $939; K: 64), (Lo: $93A; Hi: $93A; K: 4), (Lo: $93B; Hi: $93B; K: 8),
    (Lo: $93C; Hi: $93C; K: 100), (Lo: $93E; Hi: $940; K: 8), (Lo: $941; Hi: $948; K: 4),
    (Lo: $949; Hi: $94C; K: 8), (Lo: $94D; Hi: $94D; K: 36), (Lo: $94E; Hi: $94F; K: 8),
    (Lo: $951; Hi: $954; K: 100), (Lo: $955; Hi: $957; K: 4), (Lo: $958; Hi: $95F; K: 64),
    (Lo: $962; Hi: $963; K: 4), (Lo: $978; Hi: $97F; K: 64), (Lo: $981; Hi: $981; K: 4),
    (Lo: $982; Hi: $983; K: 8), (Lo: $995; Hi: $9A8; K: 64), (Lo: $9AA; Hi: $9B0; K: 64),
    (Lo: $9B2; Hi: $9B2; K: 64), (Lo: $9B6; Hi: $9B9; K: 64), (Lo: $9BC; Hi: $9BC; K: 100),
    (Lo: $9BE; Hi: $9BE; K: 4), (Lo: $9BF; Hi: $9C0; K: 8), (Lo: $9C1; Hi: $9C4; K: 4),
    (Lo: $9C7; Hi: $9C8; K: 8), (Lo: $9CB; Hi: $9CC; K: 8), (Lo: $9CD; Hi: $9CD; K: 36),
    (Lo: $9D7; Hi: $9D7; K: 4), (Lo: $9DC; Hi: $9DD; K: 64), (Lo: $9DF; Hi: $9DF; K: 64),
    (Lo: $9E2; Hi: $9E3; K: 4), (Lo: $9F0; Hi: $9F1; K: 64), (Lo: $9FE; Hi: $9FE; K: 100),
    (Lo: $A01; Hi: $A02; K: 4), (Lo: $A03; Hi: $A03; K: 8), (Lo: $A3C; Hi: $A3C; K: 100),
    (Lo: $A3E; Hi: $A40; K: 8), (Lo: $A41; Hi: $A42; K: 4), (Lo: $A47; Hi: $A48; K: 4),
    (Lo: $A4B; Hi: $A4D; K: 4), (Lo: $A51; Hi: $A51; K: 4), (Lo: $A70; Hi: $A71; K: 4),
    (Lo: $A75; Hi: $A75; K: 4), (Lo: $A81; Hi: $A82; K: 4), (Lo: $A83; Hi: $A83; K: 8),
    (Lo: $A95; Hi: $AA8; K: 64), (Lo: $AAA; Hi: $AB0; K: 64), (Lo: $AB2; Hi: $AB3; K: 64),
    (Lo: $AB5; Hi: $AB9; K: 64), (Lo: $ABC; Hi: $ABC; K: 100), (Lo: $ABE; Hi: $AC0; K: 8),
    (Lo: $AC1; Hi: $AC5; K: 4), (Lo: $AC7; Hi: $AC8; K: 4), (Lo: $AC9; Hi: $AC9; K: 8),
    (Lo: $ACB; Hi: $ACC; K: 8), (Lo: $ACD; Hi: $ACD; K: 36), (Lo: $AE2; Hi: $AE3; K: 4),
    (Lo: $AF9; Hi: $AF9; K: 64), (Lo: $AFA; Hi: $AFF; K: 4), (Lo: $B01; Hi: $B01; K: 4),
    (Lo: $B02; Hi: $B03; K: 8), (Lo: $B15; Hi: $B28; K: 64), (Lo: $B2A; Hi: $B30; K: 64),
    (Lo: $B32; Hi: $B33; K: 64), (Lo: $B35; Hi: $B39; K: 64), (Lo: $B3C; Hi: $B3C; K: 100),
    (Lo: $B3E; Hi: $B3F; K: 4), (Lo: $B40; Hi: $B40; K: 8), (Lo: $B41; Hi: $B44; K: 4),
    (Lo: $B47; Hi: $B48; K: 8), (Lo: $B4B; Hi: $B4C; K: 8), (Lo: $B4D; Hi: $B4D; K: 36),
    (Lo: $B55; Hi: $B57; K: 4), (Lo: $B5C; Hi: $B5D; K: 64), (Lo: $B5F; Hi: $B5F; K: 64),
    (Lo: $B62; Hi: $B63; K: 4), (Lo: $B71; Hi: $B71; K: 64), (Lo: $B82; Hi: $B82; K: 4),
    (Lo: $BBE; Hi: $BBE; K: 4), (Lo: $BBF; Hi: $BBF; K: 8), (Lo: $BC0; Hi: $BC0; K: 4),
    (Lo: $BC1; Hi: $BC2; K: 8), (Lo: $BC6; Hi: $BC8; K: 8), (Lo: $BCA; Hi: $BCC; K: 8),
    (Lo: $BCD; Hi: $BCD; K: 4), (Lo: $BD7; Hi: $BD7; K: 4), (Lo: $C00; Hi: $C00; K: 4),
    (Lo: $C01; Hi: $C03; K: 8), (Lo: $C04; Hi: $C04; K: 4), (Lo: $C15; Hi: $C28; K: 64),
    (Lo: $C2A; Hi: $C39; K: 64), (Lo: $C3C; Hi: $C3C; K: 100), (Lo: $C3E; Hi: $C40; K: 4),
    (Lo: $C41; Hi: $C44; K: 8), (Lo: $C46; Hi: $C48; K: 4), (Lo: $C4A; Hi: $C4C; K: 4),
    (Lo: $C4D; Hi: $C4D; K: 36), (Lo: $C55; Hi: $C56; K: 100), (Lo: $C58; Hi: $C5A; K: 64),
    (Lo: $C62; Hi: $C63; K: 4), (Lo: $C81; Hi: $C81; K: 4), (Lo: $C82; Hi: $C83; K: 8),
    (Lo: $CBC; Hi: $CBC; K: 100), (Lo: $CBE; Hi: $CBE; K: 8), (Lo: $CBF; Hi: $CBF; K: 4),
    (Lo: $CC0; Hi: $CC1; K: 8), (Lo: $CC2; Hi: $CC2; K: 4), (Lo: $CC3; Hi: $CC4; K: 8),
    (Lo: $CC6; Hi: $CC6; K: 4), (Lo: $CC7; Hi: $CC8; K: 8), (Lo: $CCA; Hi: $CCB; K: 8),
    (Lo: $CCC; Hi: $CCD; K: 4), (Lo: $CD5; Hi: $CD6; K: 4), (Lo: $CE2; Hi: $CE3; K: 4),
    (Lo: $CF3; Hi: $CF3; K: 8), (Lo: $D00; Hi: $D01; K: 4), (Lo: $D02; Hi: $D03; K: 8),
    (Lo: $D15; Hi: $D3A; K: 64), (Lo: $D3B; Hi: $D3C; K: 100), (Lo: $D3E; Hi: $D3E; K: 4),
    (Lo: $D3F; Hi: $D40; K: 8), (Lo: $D41; Hi: $D44; K: 4), (Lo: $D46; Hi: $D48; K: 8),
    (Lo: $D4A; Hi: $D4C; K: 8), (Lo: $D4D; Hi: $D4D; K: 36), (Lo: $D4E; Hi: $D4E; K: 7),
    (Lo: $D57; Hi: $D57; K: 4), (Lo: $D62; Hi: $D63; K: 4), (Lo: $D81; Hi: $D81; K: 4),
    (Lo: $D82; Hi: $D83; K: 8), (Lo: $DCA; Hi: $DCA; K: 4), (Lo: $DCF; Hi: $DCF; K: 4),
    (Lo: $DD0; Hi: $DD1; K: 8), (Lo: $DD2; Hi: $DD4; K: 4), (Lo: $DD6; Hi: $DD6; K: 4),
    (Lo: $DD8; Hi: $DDE; K: 8), (Lo: $DDF; Hi: $DDF; K: 4), (Lo: $DF2; Hi: $DF3; K: 8),
    (Lo: $E31; Hi: $E31; K: 4), (Lo: $E33; Hi: $E33; K: 8), (Lo: $E34; Hi: $E37; K: 4),
    (Lo: $E38; Hi: $E3A; K: 100), (Lo: $E47; Hi: $E47; K: 4), (Lo: $E48; Hi: $E4B; K: 100),
    (Lo: $E4C; Hi: $E4E; K: 4), (Lo: $EB1; Hi: $EB1; K: 4), (Lo: $EB3; Hi: $EB3; K: 8),
    (Lo: $EB4; Hi: $EB7; K: 4), (Lo: $EB8; Hi: $EBA; K: 100), (Lo: $EBB; Hi: $EBC; K: 4),
    (Lo: $EC8; Hi: $ECB; K: 100), (Lo: $ECC; Hi: $ECE; K: 4), (Lo: $F18; Hi: $F19; K: 100),
    (Lo: $F35; Hi: $F35; K: 100), (Lo: $F37; Hi: $F37; K: 100), (Lo: $F39; Hi: $F39; K: 100),
    (Lo: $F3E; Hi: $F3F; K: 8), (Lo: $F71; Hi: $F72; K: 100), (Lo: $F73; Hi: $F73; K: 4),
    (Lo: $F74; Hi: $F74; K: 100), (Lo: $F75; Hi: $F79; K: 4), (Lo: $F7A; Hi: $F7D; K: 100),
    (Lo: $F7E; Hi: $F7E; K: 4), (Lo: $F7F; Hi: $F7F; K: 8), (Lo: $F80; Hi: $F80; K: 100),
    (Lo: $F81; Hi: $F81; K: 4), (Lo: $F82; Hi: $F84; K: 100), (Lo: $F86; Hi: $F87; K: 100),
    (Lo: $F8D; Hi: $F97; K: 4), (Lo: $F99; Hi: $FBC; K: 4), (Lo: $FC6; Hi: $FC6; K: 100),
    (Lo: $102D; Hi: $1030; K: 4), (Lo: $1031; Hi: $1031; K: 8), (Lo: $1032; Hi: $1036; K: 4),
    (Lo: $1037; Hi: $1037; K: 100), (Lo: $1039; Hi: $103A; K: 100), (Lo: $103B; Hi: $103C; K: 8),
    (Lo: $103D; Hi: $103E; K: 4), (Lo: $1056; Hi: $1057; K: 8), (Lo: $1058; Hi: $1059; K: 4),
    (Lo: $105E; Hi: $1060; K: 4), (Lo: $1071; Hi: $1074; K: 4), (Lo: $1082; Hi: $1082; K: 4),
    (Lo: $1084; Hi: $1084; K: 8), (Lo: $1085; Hi: $1086; K: 4), (Lo: $108D; Hi: $108D; K: 100),
    (Lo: $109D; Hi: $109D; K: 4), (Lo: $1100; Hi: $115F; K: 9), (Lo: $1160; Hi: $11A7; K: 10),
    (Lo: $11A8; Hi: $11FF; K: 11), (Lo: $135D; Hi: $135F; K: 100), (Lo: $1712; Hi: $1713; K: 4),
    (Lo: $1714; Hi: $1714; K: 100), (Lo: $1715; Hi: $1715; K: 8), (Lo: $1732; Hi: $1733; K: 4),
    (Lo: $1734; Hi: $1734; K: 8), (Lo: $1752; Hi: $1753; K: 4), (Lo: $1772; Hi: $1773; K: 4),
    (Lo: $17B4; Hi: $17B5; K: 4), (Lo: $17B6; Hi: $17B6; K: 8), (Lo: $17B7; Hi: $17BD; K: 4),
    (Lo: $17BE; Hi: $17C5; K: 8), (Lo: $17C6; Hi: $17C6; K: 4), (Lo: $17C7; Hi: $17C8; K: 8),
    (Lo: $17C9; Hi: $17D1; K: 4), (Lo: $17D2; Hi: $17D2; K: 100), (Lo: $17D3; Hi: $17D3; K: 4),
    (Lo: $17DD; Hi: $17DD; K: 100), (Lo: $180B; Hi: $180D; K: 4), (Lo: $180E; Hi: $180E; K: 3),
    (Lo: $180F; Hi: $180F; K: 4), (Lo: $1885; Hi: $1886; K: 4), (Lo: $18A9; Hi: $18A9; K: 100),
    (Lo: $1920; Hi: $1922; K: 4), (Lo: $1923; Hi: $1926; K: 8), (Lo: $1927; Hi: $1928; K: 4),
    (Lo: $1929; Hi: $192B; K: 8), (Lo: $1930; Hi: $1931; K: 8), (Lo: $1932; Hi: $1932; K: 4),
    (Lo: $1933; Hi: $1938; K: 8), (Lo: $1939; Hi: $193B; K: 100), (Lo: $1A17; Hi: $1A18; K: 100),
    (Lo: $1A19; Hi: $1A1A; K: 8), (Lo: $1A1B; Hi: $1A1B; K: 4), (Lo: $1A55; Hi: $1A55; K: 8),
    (Lo: $1A56; Hi: $1A56; K: 4), (Lo: $1A57; Hi: $1A57; K: 8), (Lo: $1A58; Hi: $1A5E; K: 4),
    (Lo: $1A60; Hi: $1A60; K: 100), (Lo: $1A62; Hi: $1A62; K: 4), (Lo: $1A65; Hi: $1A6C; K: 4),
    (Lo: $1A6D; Hi: $1A72; K: 8), (Lo: $1A73; Hi: $1A74; K: 4), (Lo: $1A75; Hi: $1A7C; K: 100),
    (Lo: $1A7F; Hi: $1A7F; K: 100), (Lo: $1AB0; Hi: $1ABD; K: 100), (Lo: $1ABE; Hi: $1ABE; K: 4),
    (Lo: $1ABF; Hi: $1ACE; K: 100), (Lo: $1B00; Hi: $1B03; K: 4), (Lo: $1B04; Hi: $1B04; K: 8),
    (Lo: $1B34; Hi: $1B34; K: 100), (Lo: $1B35; Hi: $1B3A; K: 4), (Lo: $1B3B; Hi: $1B3B; K: 8),
    (Lo: $1B3C; Hi: $1B3C; K: 4), (Lo: $1B3D; Hi: $1B41; K: 8), (Lo: $1B42; Hi: $1B42; K: 4),
    (Lo: $1B43; Hi: $1B44; K: 8), (Lo: $1B6B; Hi: $1B73; K: 100), (Lo: $1B80; Hi: $1B81; K: 4),
    (Lo: $1B82; Hi: $1B82; K: 8), (Lo: $1BA1; Hi: $1BA1; K: 8), (Lo: $1BA2; Hi: $1BA5; K: 4),
    (Lo: $1BA6; Hi: $1BA7; K: 8), (Lo: $1BA8; Hi: $1BA9; K: 4), (Lo: $1BAA; Hi: $1BAA; K: 8),
    (Lo: $1BAB; Hi: $1BAB; K: 100), (Lo: $1BAC; Hi: $1BAD; K: 4), (Lo: $1BE6; Hi: $1BE6; K: 100),
    (Lo: $1BE7; Hi: $1BE7; K: 8), (Lo: $1BE8; Hi: $1BE9; K: 4), (Lo: $1BEA; Hi: $1BEC; K: 8),
    (Lo: $1BED; Hi: $1BED; K: 4), (Lo: $1BEE; Hi: $1BEE; K: 8), (Lo: $1BEF; Hi: $1BF1; K: 4),
    (Lo: $1BF2; Hi: $1BF3; K: 8), (Lo: $1C24; Hi: $1C2B; K: 8), (Lo: $1C2C; Hi: $1C33; K: 4),
    (Lo: $1C34; Hi: $1C35; K: 8), (Lo: $1C36; Hi: $1C36; K: 4), (Lo: $1C37; Hi: $1C37; K: 100),
    (Lo: $1CD0; Hi: $1CD2; K: 100), (Lo: $1CD4; Hi: $1CE0; K: 100), (Lo: $1CE1; Hi: $1CE1; K: 8),
    (Lo: $1CE2; Hi: $1CE8; K: 100), (Lo: $1CED; Hi: $1CED; K: 100), (Lo: $1CF4; Hi: $1CF4; K: 100),
    (Lo: $1CF7; Hi: $1CF7; K: 8), (Lo: $1CF8; Hi: $1CF9; K: 100), (Lo: $1DC0; Hi: $1DFF; K: 100),
    (Lo: $200B; Hi: $200B; K: 3), (Lo: $200C; Hi: $200C; K: 4), (Lo: $200D; Hi: $200D; K: 101),
    (Lo: $200E; Hi: $200F; K: 3), (Lo: $2028; Hi: $202E; K: 3), (Lo: $203C; Hi: $203C; K: 16),
    (Lo: $2049; Hi: $2049; K: 16), (Lo: $2060; Hi: $206F; K: 3), (Lo: $20D0; Hi: $20DC; K: 100),
    (Lo: $20DD; Hi: $20E0; K: 4), (Lo: $20E1; Hi: $20E1; K: 100), (Lo: $20E2; Hi: $20E4; K: 4),
    (Lo: $20E5; Hi: $20F0; K: 100), (Lo: $2122; Hi: $2122; K: 16), (Lo: $2139; Hi: $2139; K: 16),
    (Lo: $2194; Hi: $2199; K: 16), (Lo: $21A9; Hi: $21AA; K: 16), (Lo: $231A; Hi: $231B; K: 16),
    (Lo: $2328; Hi: $2328; K: 16), (Lo: $2388; Hi: $2388; K: 16), (Lo: $23CF; Hi: $23CF; K: 16),
    (Lo: $23E9; Hi: $23F3; K: 16), (Lo: $23F8; Hi: $23FA; K: 16), (Lo: $24C2; Hi: $24C2; K: 16),
    (Lo: $25AA; Hi: $25AB; K: 16), (Lo: $25B6; Hi: $25B6; K: 16), (Lo: $25C0; Hi: $25C0; K: 16),
    (Lo: $25FB; Hi: $25FE; K: 16), (Lo: $2600; Hi: $2605; K: 16), (Lo: $2607; Hi: $2612; K: 16),
    (Lo: $2614; Hi: $2685; K: 16), (Lo: $2690; Hi: $2705; K: 16), (Lo: $2708; Hi: $2712; K: 16),
    (Lo: $2714; Hi: $2714; K: 16), (Lo: $2716; Hi: $2716; K: 16), (Lo: $271D; Hi: $271D; K: 16),
    (Lo: $2721; Hi: $2721; K: 16), (Lo: $2728; Hi: $2728; K: 16), (Lo: $2733; Hi: $2734; K: 16),
    (Lo: $2744; Hi: $2744; K: 16), (Lo: $2747; Hi: $2747; K: 16), (Lo: $274C; Hi: $274C; K: 16),
    (Lo: $274E; Hi: $274E; K: 16), (Lo: $2753; Hi: $2755; K: 16), (Lo: $2757; Hi: $2757; K: 16),
    (Lo: $2763; Hi: $2767; K: 16), (Lo: $2795; Hi: $2797; K: 16), (Lo: $27A1; Hi: $27A1; K: 16),
    (Lo: $27B0; Hi: $27B0; K: 16), (Lo: $27BF; Hi: $27BF; K: 16), (Lo: $2934; Hi: $2935; K: 16),
    (Lo: $2B05; Hi: $2B07; K: 16), (Lo: $2B1B; Hi: $2B1C; K: 16), (Lo: $2B50; Hi: $2B50; K: 16),
    (Lo: $2B55; Hi: $2B55; K: 16), (Lo: $2CEF; Hi: $2CF1; K: 100), (Lo: $2D7F; Hi: $2D7F; K: 100),
    (Lo: $2DE0; Hi: $2DFF; K: 100), (Lo: $302A; Hi: $302F; K: 100), (Lo: $3030; Hi: $3030; K: 16),
    (Lo: $303D; Hi: $303D; K: 16), (Lo: $3099; Hi: $309A; K: 100), (Lo: $3297; Hi: $3297; K: 16),
    (Lo: $3299; Hi: $3299; K: 16), (Lo: $A66F; Hi: $A66F; K: 100), (Lo: $A670; Hi: $A672; K: 4),
    (Lo: $A674; Hi: $A67D; K: 100), (Lo: $A69E; Hi: $A69F; K: 100), (Lo: $A6F0; Hi: $A6F1; K: 100),
    (Lo: $A802; Hi: $A802; K: 4), (Lo: $A806; Hi: $A806; K: 4), (Lo: $A80B; Hi: $A80B; K: 4),
    (Lo: $A823; Hi: $A824; K: 8), (Lo: $A825; Hi: $A826; K: 4), (Lo: $A827; Hi: $A827; K: 8),
    (Lo: $A82C; Hi: $A82C; K: 100), (Lo: $A880; Hi: $A881; K: 8), (Lo: $A8B4; Hi: $A8C3; K: 8),
    (Lo: $A8C4; Hi: $A8C5; K: 4), (Lo: $A8E0; Hi: $A8F1; K: 100), (Lo: $A8FF; Hi: $A8FF; K: 4),
    (Lo: $A926; Hi: $A92A; K: 4), (Lo: $A92B; Hi: $A92D; K: 100), (Lo: $A947; Hi: $A951; K: 4),
    (Lo: $A952; Hi: $A953; K: 8), (Lo: $A960; Hi: $A97C; K: 9), (Lo: $A980; Hi: $A982; K: 4),
    (Lo: $A983; Hi: $A983; K: 8), (Lo: $A9B3; Hi: $A9B3; K: 100), (Lo: $A9B4; Hi: $A9B5; K: 8),
    (Lo: $A9B6; Hi: $A9B9; K: 4), (Lo: $A9BA; Hi: $A9BB; K: 8), (Lo: $A9BC; Hi: $A9BD; K: 4),
    (Lo: $A9BE; Hi: $A9C0; K: 8), (Lo: $A9E5; Hi: $A9E5; K: 4), (Lo: $AA29; Hi: $AA2E; K: 4),
    (Lo: $AA2F; Hi: $AA30; K: 8), (Lo: $AA31; Hi: $AA32; K: 4), (Lo: $AA33; Hi: $AA34; K: 8),
    (Lo: $AA35; Hi: $AA36; K: 4), (Lo: $AA43; Hi: $AA43; K: 4), (Lo: $AA4C; Hi: $AA4C; K: 4),
    (Lo: $AA4D; Hi: $AA4D; K: 8), (Lo: $AA7C; Hi: $AA7C; K: 4), (Lo: $AAB0; Hi: $AAB0; K: 100),
    (Lo: $AAB2; Hi: $AAB4; K: 100), (Lo: $AAB7; Hi: $AAB8; K: 100), (Lo: $AABE; Hi: $AABF; K: 100),
    (Lo: $AAC1; Hi: $AAC1; K: 100), (Lo: $AAEB; Hi: $AAEB; K: 8), (Lo: $AAEC; Hi: $AAED; K: 4),
    (Lo: $AAEE; Hi: $AAEF; K: 8), (Lo: $AAF5; Hi: $AAF5; K: 8), (Lo: $AAF6; Hi: $AAF6; K: 100),
    (Lo: $ABE3; Hi: $ABE4; K: 8), (Lo: $ABE5; Hi: $ABE5; K: 4), (Lo: $ABE6; Hi: $ABE7; K: 8),
    (Lo: $ABE8; Hi: $ABE8; K: 4), (Lo: $ABE9; Hi: $ABEA; K: 8), (Lo: $ABEC; Hi: $ABEC; K: 8),
    (Lo: $ABED; Hi: $ABED; K: 100), (Lo: $D7B0; Hi: $D7C6; K: 10), (Lo: $D7CB; Hi: $D7FB; K: 11),
    (Lo: $FB1E; Hi: $FB1E; K: 100), (Lo: $FE00; Hi: $FE0F; K: 4), (Lo: $FE20; Hi: $FE2F; K: 100),
    (Lo: $FEFF; Hi: $FEFF; K: 3), (Lo: $FF9E; Hi: $FF9F; K: 4), (Lo: $FFF0; Hi: $FFFB; K: 3),
    (Lo: $101FD; Hi: $101FD; K: 100), (Lo: $102E0; Hi: $102E0; K: 100), (Lo: $10376; Hi: $1037A; K: 100),
    (Lo: $10A01; Hi: $10A03; K: 4), (Lo: $10A05; Hi: $10A06; K: 4), (Lo: $10A0C; Hi: $10A0C; K: 4),
    (Lo: $10A0D; Hi: $10A0D; K: 100), (Lo: $10A0E; Hi: $10A0E; K: 4), (Lo: $10A0F; Hi: $10A0F; K: 100),
    (Lo: $10A38; Hi: $10A3A; K: 100), (Lo: $10A3F; Hi: $10A3F; K: 100), (Lo: $10AE5; Hi: $10AE6; K: 100),
    (Lo: $10D24; Hi: $10D27; K: 100), (Lo: $10EAB; Hi: $10EAC; K: 100), (Lo: $10EFD; Hi: $10EFF; K: 100),
    (Lo: $10F46; Hi: $10F50; K: 100), (Lo: $10F82; Hi: $10F85; K: 100), (Lo: $11000; Hi: $11000; K: 8),
    (Lo: $11001; Hi: $11001; K: 4), (Lo: $11002; Hi: $11002; K: 8), (Lo: $11038; Hi: $11046; K: 4),
    (Lo: $11070; Hi: $11070; K: 100), (Lo: $11073; Hi: $11074; K: 4), (Lo: $1107F; Hi: $1107F; K: 100),
    (Lo: $11080; Hi: $11081; K: 4), (Lo: $11082; Hi: $11082; K: 8), (Lo: $110B0; Hi: $110B2; K: 8),
    (Lo: $110B3; Hi: $110B6; K: 4), (Lo: $110B7; Hi: $110B8; K: 8), (Lo: $110B9; Hi: $110B9; K: 4),
    (Lo: $110BA; Hi: $110BA; K: 100), (Lo: $110BD; Hi: $110BD; K: 7), (Lo: $110C2; Hi: $110C2; K: 4),
    (Lo: $110CD; Hi: $110CD; K: 7), (Lo: $11100; Hi: $11102; K: 100), (Lo: $11127; Hi: $1112B; K: 4),
    (Lo: $1112C; Hi: $1112C; K: 8), (Lo: $1112D; Hi: $11132; K: 4), (Lo: $11133; Hi: $11134; K: 100),
    (Lo: $11145; Hi: $11146; K: 8), (Lo: $11173; Hi: $11173; K: 100), (Lo: $11180; Hi: $11181; K: 4),
    (Lo: $11182; Hi: $11182; K: 8), (Lo: $111B3; Hi: $111B5; K: 8), (Lo: $111B6; Hi: $111BE; K: 4),
    (Lo: $111BF; Hi: $111C0; K: 8), (Lo: $111C2; Hi: $111C3; K: 7), (Lo: $111C9; Hi: $111C9; K: 4),
    (Lo: $111CA; Hi: $111CA; K: 100), (Lo: $111CB; Hi: $111CC; K: 4), (Lo: $111CE; Hi: $111CE; K: 8),
    (Lo: $111CF; Hi: $111CF; K: 4), (Lo: $1122C; Hi: $1122E; K: 8), (Lo: $1122F; Hi: $11231; K: 4),
    (Lo: $11232; Hi: $11233; K: 8), (Lo: $11234; Hi: $11234; K: 4), (Lo: $11235; Hi: $11235; K: 8),
    (Lo: $11236; Hi: $11236; K: 100), (Lo: $11237; Hi: $11237; K: 4), (Lo: $1123E; Hi: $1123E; K: 4),
    (Lo: $11241; Hi: $11241; K: 4), (Lo: $112DF; Hi: $112DF; K: 4), (Lo: $112E0; Hi: $112E2; K: 8),
    (Lo: $112E3; Hi: $112E8; K: 4), (Lo: $112E9; Hi: $112EA; K: 100), (Lo: $11300; Hi: $11301; K: 4),
    (Lo: $11302; Hi: $11303; K: 8), (Lo: $1133B; Hi: $1133C; K: 100), (Lo: $1133E; Hi: $1133E; K: 4),
    (Lo: $1133F; Hi: $1133F; K: 8), (Lo: $11340; Hi: $11340; K: 4), (Lo: $11341; Hi: $11344; K: 8),
    (Lo: $11347; Hi: $11348; K: 8), (Lo: $1134B; Hi: $1134D; K: 8), (Lo: $11357; Hi: $11357; K: 4),
    (Lo: $11362; Hi: $11363; K: 8), (Lo: $11366; Hi: $1136C; K: 100), (Lo: $11370; Hi: $11374; K: 100),
    (Lo: $11435; Hi: $11437; K: 8), (Lo: $11438; Hi: $1143F; K: 4), (Lo: $11440; Hi: $11441; K: 8),
    (Lo: $11442; Hi: $11444; K: 4), (Lo: $11445; Hi: $11445; K: 8), (Lo: $11446; Hi: $11446; K: 100),
    (Lo: $1145E; Hi: $1145E; K: 100), (Lo: $114B0; Hi: $114B0; K: 4), (Lo: $114B1; Hi: $114B2; K: 8),
    (Lo: $114B3; Hi: $114B8; K: 4), (Lo: $114B9; Hi: $114B9; K: 8), (Lo: $114BA; Hi: $114BA; K: 4),
    (Lo: $114BB; Hi: $114BC; K: 8), (Lo: $114BD; Hi: $114BD; K: 4), (Lo: $114BE; Hi: $114BE; K: 8),
    (Lo: $114BF; Hi: $114C0; K: 4), (Lo: $114C1; Hi: $114C1; K: 8), (Lo: $114C2; Hi: $114C2; K: 4),
    (Lo: $114C3; Hi: $114C3; K: 100), (Lo: $115AF; Hi: $115AF; K: 4), (Lo: $115B0; Hi: $115B1; K: 8),
    (Lo: $115B2; Hi: $115B5; K: 4), (Lo: $115B8; Hi: $115BB; K: 8), (Lo: $115BC; Hi: $115BD; K: 4),
    (Lo: $115BE; Hi: $115BE; K: 8), (Lo: $115BF; Hi: $115BF; K: 4), (Lo: $115C0; Hi: $115C0; K: 100),
    (Lo: $115DC; Hi: $115DD; K: 4), (Lo: $11630; Hi: $11632; K: 8), (Lo: $11633; Hi: $1163A; K: 4),
    (Lo: $1163B; Hi: $1163C; K: 8), (Lo: $1163D; Hi: $1163D; K: 4), (Lo: $1163E; Hi: $1163E; K: 8),
    (Lo: $1163F; Hi: $11640; K: 4), (Lo: $116AB; Hi: $116AB; K: 4), (Lo: $116AC; Hi: $116AC; K: 8),
    (Lo: $116AD; Hi: $116AD; K: 4), (Lo: $116AE; Hi: $116AF; K: 8), (Lo: $116B0; Hi: $116B5; K: 4),
    (Lo: $116B6; Hi: $116B6; K: 8), (Lo: $116B7; Hi: $116B7; K: 100), (Lo: $1171D; Hi: $1171F; K: 4),
    (Lo: $11722; Hi: $11725; K: 4), (Lo: $11726; Hi: $11726; K: 8), (Lo: $11727; Hi: $1172A; K: 4),
    (Lo: $1172B; Hi: $1172B; K: 100), (Lo: $1182C; Hi: $1182E; K: 8), (Lo: $1182F; Hi: $11837; K: 4),
    (Lo: $11838; Hi: $11838; K: 8), (Lo: $11839; Hi: $11839; K: 4), (Lo: $1183A; Hi: $1183A; K: 100),
    (Lo: $11930; Hi: $11930; K: 4), (Lo: $11931; Hi: $11935; K: 8), (Lo: $11937; Hi: $11938; K: 8),
    (Lo: $1193B; Hi: $1193C; K: 4), (Lo: $1193D; Hi: $1193D; K: 8), (Lo: $1193E; Hi: $1193E; K: 100),
    (Lo: $1193F; Hi: $1193F; K: 7), (Lo: $11940; Hi: $11940; K: 8), (Lo: $11941; Hi: $11941; K: 7),
    (Lo: $11942; Hi: $11942; K: 8), (Lo: $11943; Hi: $11943; K: 100), (Lo: $119D1; Hi: $119D3; K: 8),
    (Lo: $119D4; Hi: $119D7; K: 4), (Lo: $119DA; Hi: $119DB; K: 4), (Lo: $119DC; Hi: $119DF; K: 8),
    (Lo: $119E0; Hi: $119E0; K: 4), (Lo: $119E4; Hi: $119E4; K: 8), (Lo: $11A01; Hi: $11A0A; K: 4),
    (Lo: $11A33; Hi: $11A33; K: 4), (Lo: $11A34; Hi: $11A34; K: 100), (Lo: $11A35; Hi: $11A38; K: 4),
    (Lo: $11A39; Hi: $11A39; K: 8), (Lo: $11A3A; Hi: $11A3A; K: 7), (Lo: $11A3B; Hi: $11A3E; K: 4),
    (Lo: $11A47; Hi: $11A47; K: 100), (Lo: $11A51; Hi: $11A56; K: 4), (Lo: $11A57; Hi: $11A58; K: 8),
    (Lo: $11A59; Hi: $11A5B; K: 4), (Lo: $11A84; Hi: $11A89; K: 7), (Lo: $11A8A; Hi: $11A96; K: 4),
    (Lo: $11A97; Hi: $11A97; K: 8), (Lo: $11A98; Hi: $11A98; K: 4), (Lo: $11A99; Hi: $11A99; K: 100),
    (Lo: $11C2F; Hi: $11C2F; K: 8), (Lo: $11C30; Hi: $11C36; K: 4), (Lo: $11C38; Hi: $11C3D; K: 4),
    (Lo: $11C3E; Hi: $11C3E; K: 8), (Lo: $11C3F; Hi: $11C3F; K: 4), (Lo: $11C92; Hi: $11CA7; K: 4),
    (Lo: $11CA9; Hi: $11CA9; K: 8), (Lo: $11CAA; Hi: $11CB0; K: 4), (Lo: $11CB1; Hi: $11CB1; K: 8),
    (Lo: $11CB2; Hi: $11CB3; K: 4), (Lo: $11CB4; Hi: $11CB4; K: 8), (Lo: $11CB5; Hi: $11CB6; K: 4),
    (Lo: $11D31; Hi: $11D36; K: 4), (Lo: $11D3A; Hi: $11D3A; K: 4), (Lo: $11D3C; Hi: $11D3D; K: 4),
    (Lo: $11D3F; Hi: $11D41; K: 4), (Lo: $11D42; Hi: $11D42; K: 100), (Lo: $11D43; Hi: $11D43; K: 4),
    (Lo: $11D44; Hi: $11D45; K: 100), (Lo: $11D46; Hi: $11D46; K: 7), (Lo: $11D47; Hi: $11D47; K: 4),
    (Lo: $11D8A; Hi: $11D8E; K: 8), (Lo: $11D90; Hi: $11D91; K: 4), (Lo: $11D93; Hi: $11D94; K: 8),
    (Lo: $11D95; Hi: $11D95; K: 4), (Lo: $11D96; Hi: $11D96; K: 8), (Lo: $11D97; Hi: $11D97; K: 100),
    (Lo: $11EF3; Hi: $11EF4; K: 4), (Lo: $11EF5; Hi: $11EF6; K: 8), (Lo: $11F00; Hi: $11F01; K: 4),
    (Lo: $11F02; Hi: $11F02; K: 7), (Lo: $11F03; Hi: $11F03; K: 8), (Lo: $11F34; Hi: $11F35; K: 8),
    (Lo: $11F36; Hi: $11F3A; K: 4), (Lo: $11F3E; Hi: $11F3F; K: 8), (Lo: $11F40; Hi: $11F40; K: 4),
    (Lo: $11F41; Hi: $11F41; K: 8), (Lo: $11F42; Hi: $11F42; K: 100), (Lo: $13430; Hi: $1343F; K: 3),
    (Lo: $13440; Hi: $13440; K: 4), (Lo: $13447; Hi: $13455; K: 4), (Lo: $16AF0; Hi: $16AF4; K: 100),
    (Lo: $16B30; Hi: $16B36; K: 100), (Lo: $16F4F; Hi: $16F4F; K: 4), (Lo: $16F51; Hi: $16F87; K: 8),
    (Lo: $16F8F; Hi: $16F92; K: 4), (Lo: $16FE4; Hi: $16FE4; K: 4), (Lo: $16FF0; Hi: $16FF1; K: 8),
    (Lo: $1BC9D; Hi: $1BC9D; K: 4), (Lo: $1BC9E; Hi: $1BC9E; K: 100), (Lo: $1BCA0; Hi: $1BCA3; K: 3),
    (Lo: $1CF00; Hi: $1CF2D; K: 4), (Lo: $1CF30; Hi: $1CF46; K: 4), (Lo: $1D165; Hi: $1D165; K: 100),
    (Lo: $1D166; Hi: $1D166; K: 8), (Lo: $1D167; Hi: $1D169; K: 100), (Lo: $1D16D; Hi: $1D16D; K: 8),
    (Lo: $1D16E; Hi: $1D172; K: 100), (Lo: $1D173; Hi: $1D17A; K: 3), (Lo: $1D17B; Hi: $1D182; K: 100),
    (Lo: $1D185; Hi: $1D18B; K: 100), (Lo: $1D1AA; Hi: $1D1AD; K: 100), (Lo: $1D242; Hi: $1D244; K: 100),
    (Lo: $1DA00; Hi: $1DA36; K: 4), (Lo: $1DA3B; Hi: $1DA6C; K: 4), (Lo: $1DA75; Hi: $1DA75; K: 4),
    (Lo: $1DA84; Hi: $1DA84; K: 4), (Lo: $1DA9B; Hi: $1DA9F; K: 4), (Lo: $1DAA1; Hi: $1DAAF; K: 4),
    (Lo: $1E000; Hi: $1E006; K: 100), (Lo: $1E008; Hi: $1E018; K: 100), (Lo: $1E01B; Hi: $1E021; K: 100),
    (Lo: $1E023; Hi: $1E024; K: 100), (Lo: $1E026; Hi: $1E02A; K: 100), (Lo: $1E08F; Hi: $1E08F; K: 100),
    (Lo: $1E130; Hi: $1E136; K: 100), (Lo: $1E2AE; Hi: $1E2AE; K: 100), (Lo: $1E2EC; Hi: $1E2EF; K: 100),
    (Lo: $1E4EC; Hi: $1E4EF; K: 100), (Lo: $1E8D0; Hi: $1E8D6; K: 100), (Lo: $1E944; Hi: $1E94A; K: 100),
    (Lo: $1F000; Hi: $1F0FF; K: 16), (Lo: $1F10D; Hi: $1F10F; K: 16), (Lo: $1F12F; Hi: $1F12F; K: 16),
    (Lo: $1F16C; Hi: $1F171; K: 16), (Lo: $1F17E; Hi: $1F17F; K: 16), (Lo: $1F18E; Hi: $1F18E; K: 16),
    (Lo: $1F191; Hi: $1F19A; K: 16), (Lo: $1F1AD; Hi: $1F1E5; K: 16), (Lo: $1F1E6; Hi: $1F1FF; K: 6),
    (Lo: $1F201; Hi: $1F20F; K: 16), (Lo: $1F21A; Hi: $1F21A; K: 16), (Lo: $1F22F; Hi: $1F22F; K: 16),
    (Lo: $1F232; Hi: $1F23A; K: 16), (Lo: $1F23C; Hi: $1F23F; K: 16), (Lo: $1F249; Hi: $1F3FA; K: 16),
    (Lo: $1F3FB; Hi: $1F3FF; K: 4), (Lo: $1F400; Hi: $1F53D; K: 16), (Lo: $1F546; Hi: $1F64F; K: 16),
    (Lo: $1F680; Hi: $1F6FF; K: 16), (Lo: $1F774; Hi: $1F77F; K: 16), (Lo: $1F7D5; Hi: $1F7FF; K: 16),
    (Lo: $1F80C; Hi: $1F80F; K: 16), (Lo: $1F848; Hi: $1F84F; K: 16), (Lo: $1F85A; Hi: $1F85F; K: 16),
    (Lo: $1F888; Hi: $1F88F; K: 16), (Lo: $1F8AE; Hi: $1F8FF; K: 16), (Lo: $1F90C; Hi: $1F93A; K: 16),
    (Lo: $1F93C; Hi: $1F945; K: 16), (Lo: $1F947; Hi: $1FAFF; K: 16), (Lo: $1FC00; Hi: $1FFFD; K: 16),
    (Lo: $E0000; Hi: $E001F; K: 3), (Lo: $E0020; Hi: $E007F; K: 4), (Lo: $E0080; Hi: $E00FF; K: 3),
    (Lo: $E0100; Hi: $E01EF; K: 4), (Lo: $E01F0; Hi: $E0FFF; K: 3));
  GcMarks: array[0..524] of TGcRange = (
    (Lo: $300; Hi: $36F; K: 1), (Lo: $483; Hi: $489; K: 1), (Lo: $591; Hi: $5BD; K: 1),
    (Lo: $5BF; Hi: $5BF; K: 1), (Lo: $5C1; Hi: $5C2; K: 1), (Lo: $5C4; Hi: $5C5; K: 1),
    (Lo: $5C7; Hi: $5C7; K: 1), (Lo: $610; Hi: $61A; K: 1), (Lo: $64B; Hi: $65F; K: 1),
    (Lo: $670; Hi: $670; K: 1), (Lo: $6D6; Hi: $6DC; K: 1), (Lo: $6DF; Hi: $6E4; K: 1),
    (Lo: $6E7; Hi: $6E8; K: 1), (Lo: $6EA; Hi: $6ED; K: 1), (Lo: $711; Hi: $711; K: 1),
    (Lo: $730; Hi: $74A; K: 1), (Lo: $7A6; Hi: $7B0; K: 1), (Lo: $7EB; Hi: $7F3; K: 1),
    (Lo: $7FD; Hi: $7FD; K: 1), (Lo: $816; Hi: $819; K: 1), (Lo: $81B; Hi: $823; K: 1),
    (Lo: $825; Hi: $827; K: 1), (Lo: $829; Hi: $82D; K: 1), (Lo: $859; Hi: $85B; K: 1),
    (Lo: $898; Hi: $89F; K: 1), (Lo: $8CA; Hi: $8E1; K: 1), (Lo: $8E3; Hi: $902; K: 1),
    (Lo: $903; Hi: $903; K: 2), (Lo: $93A; Hi: $93A; K: 1), (Lo: $93B; Hi: $93B; K: 2),
    (Lo: $93C; Hi: $93C; K: 1), (Lo: $93E; Hi: $940; K: 2), (Lo: $941; Hi: $948; K: 1),
    (Lo: $949; Hi: $94C; K: 2), (Lo: $94D; Hi: $94D; K: 1), (Lo: $94E; Hi: $94F; K: 2),
    (Lo: $951; Hi: $957; K: 1), (Lo: $962; Hi: $963; K: 1), (Lo: $981; Hi: $981; K: 1),
    (Lo: $982; Hi: $983; K: 2), (Lo: $9BC; Hi: $9BC; K: 1), (Lo: $9BE; Hi: $9C0; K: 2),
    (Lo: $9C1; Hi: $9C4; K: 1), (Lo: $9C7; Hi: $9C8; K: 2), (Lo: $9CB; Hi: $9CC; K: 2),
    (Lo: $9CD; Hi: $9CD; K: 1), (Lo: $9D7; Hi: $9D7; K: 2), (Lo: $9E2; Hi: $9E3; K: 1),
    (Lo: $9FE; Hi: $9FE; K: 1), (Lo: $A01; Hi: $A02; K: 1), (Lo: $A03; Hi: $A03; K: 2),
    (Lo: $A3C; Hi: $A3C; K: 1), (Lo: $A3E; Hi: $A40; K: 2), (Lo: $A41; Hi: $A42; K: 1),
    (Lo: $A47; Hi: $A48; K: 1), (Lo: $A4B; Hi: $A4D; K: 1), (Lo: $A51; Hi: $A51; K: 1),
    (Lo: $A70; Hi: $A71; K: 1), (Lo: $A75; Hi: $A75; K: 1), (Lo: $A81; Hi: $A82; K: 1),
    (Lo: $A83; Hi: $A83; K: 2), (Lo: $ABC; Hi: $ABC; K: 1), (Lo: $ABE; Hi: $AC0; K: 2),
    (Lo: $AC1; Hi: $AC5; K: 1), (Lo: $AC7; Hi: $AC8; K: 1), (Lo: $AC9; Hi: $AC9; K: 2),
    (Lo: $ACB; Hi: $ACC; K: 2), (Lo: $ACD; Hi: $ACD; K: 1), (Lo: $AE2; Hi: $AE3; K: 1),
    (Lo: $AFA; Hi: $AFF; K: 1), (Lo: $B01; Hi: $B01; K: 1), (Lo: $B02; Hi: $B03; K: 2),
    (Lo: $B3C; Hi: $B3C; K: 1), (Lo: $B3E; Hi: $B3E; K: 2), (Lo: $B3F; Hi: $B3F; K: 1),
    (Lo: $B40; Hi: $B40; K: 2), (Lo: $B41; Hi: $B44; K: 1), (Lo: $B47; Hi: $B48; K: 2),
    (Lo: $B4B; Hi: $B4C; K: 2), (Lo: $B4D; Hi: $B4D; K: 1), (Lo: $B55; Hi: $B56; K: 1),
    (Lo: $B57; Hi: $B57; K: 2), (Lo: $B62; Hi: $B63; K: 1), (Lo: $B82; Hi: $B82; K: 1),
    (Lo: $BBE; Hi: $BBF; K: 2), (Lo: $BC0; Hi: $BC0; K: 1), (Lo: $BC1; Hi: $BC2; K: 2),
    (Lo: $BC6; Hi: $BC8; K: 2), (Lo: $BCA; Hi: $BCC; K: 2), (Lo: $BCD; Hi: $BCD; K: 1),
    (Lo: $BD7; Hi: $BD7; K: 2), (Lo: $C00; Hi: $C00; K: 1), (Lo: $C01; Hi: $C03; K: 2),
    (Lo: $C04; Hi: $C04; K: 1), (Lo: $C3C; Hi: $C3C; K: 1), (Lo: $C3E; Hi: $C40; K: 1),
    (Lo: $C41; Hi: $C44; K: 2), (Lo: $C46; Hi: $C48; K: 1), (Lo: $C4A; Hi: $C4D; K: 1),
    (Lo: $C55; Hi: $C56; K: 1), (Lo: $C62; Hi: $C63; K: 1), (Lo: $C81; Hi: $C81; K: 1),
    (Lo: $C82; Hi: $C83; K: 2), (Lo: $CBC; Hi: $CBC; K: 1), (Lo: $CBE; Hi: $CBE; K: 2),
    (Lo: $CBF; Hi: $CBF; K: 1), (Lo: $CC0; Hi: $CC4; K: 2), (Lo: $CC6; Hi: $CC6; K: 1),
    (Lo: $CC7; Hi: $CC8; K: 2), (Lo: $CCA; Hi: $CCB; K: 2), (Lo: $CCC; Hi: $CCD; K: 1),
    (Lo: $CD5; Hi: $CD6; K: 2), (Lo: $CE2; Hi: $CE3; K: 1), (Lo: $CF3; Hi: $CF3; K: 2),
    (Lo: $D00; Hi: $D01; K: 1), (Lo: $D02; Hi: $D03; K: 2), (Lo: $D3B; Hi: $D3C; K: 1),
    (Lo: $D3E; Hi: $D40; K: 2), (Lo: $D41; Hi: $D44; K: 1), (Lo: $D46; Hi: $D48; K: 2),
    (Lo: $D4A; Hi: $D4C; K: 2), (Lo: $D4D; Hi: $D4D; K: 1), (Lo: $D57; Hi: $D57; K: 2),
    (Lo: $D62; Hi: $D63; K: 1), (Lo: $D81; Hi: $D81; K: 1), (Lo: $D82; Hi: $D83; K: 2),
    (Lo: $DCA; Hi: $DCA; K: 1), (Lo: $DCF; Hi: $DD1; K: 2), (Lo: $DD2; Hi: $DD4; K: 1),
    (Lo: $DD6; Hi: $DD6; K: 1), (Lo: $DD8; Hi: $DDF; K: 2), (Lo: $DF2; Hi: $DF3; K: 2),
    (Lo: $E31; Hi: $E31; K: 1), (Lo: $E34; Hi: $E3A; K: 1), (Lo: $E47; Hi: $E4E; K: 1),
    (Lo: $EB1; Hi: $EB1; K: 1), (Lo: $EB4; Hi: $EBC; K: 1), (Lo: $EC8; Hi: $ECE; K: 1),
    (Lo: $F18; Hi: $F19; K: 1), (Lo: $F35; Hi: $F35; K: 1), (Lo: $F37; Hi: $F37; K: 1),
    (Lo: $F39; Hi: $F39; K: 1), (Lo: $F3E; Hi: $F3F; K: 2), (Lo: $F71; Hi: $F7E; K: 1),
    (Lo: $F7F; Hi: $F7F; K: 2), (Lo: $F80; Hi: $F84; K: 1), (Lo: $F86; Hi: $F87; K: 1),
    (Lo: $F8D; Hi: $F97; K: 1), (Lo: $F99; Hi: $FBC; K: 1), (Lo: $FC6; Hi: $FC6; K: 1),
    (Lo: $102B; Hi: $102C; K: 2), (Lo: $102D; Hi: $1030; K: 1), (Lo: $1031; Hi: $1031; K: 2),
    (Lo: $1032; Hi: $1037; K: 1), (Lo: $1038; Hi: $1038; K: 2), (Lo: $1039; Hi: $103A; K: 1),
    (Lo: $103B; Hi: $103C; K: 2), (Lo: $103D; Hi: $103E; K: 1), (Lo: $1056; Hi: $1057; K: 2),
    (Lo: $1058; Hi: $1059; K: 1), (Lo: $105E; Hi: $1060; K: 1), (Lo: $1062; Hi: $1064; K: 2),
    (Lo: $1067; Hi: $106D; K: 2), (Lo: $1071; Hi: $1074; K: 1), (Lo: $1082; Hi: $1082; K: 1),
    (Lo: $1083; Hi: $1084; K: 2), (Lo: $1085; Hi: $1086; K: 1), (Lo: $1087; Hi: $108C; K: 2),
    (Lo: $108D; Hi: $108D; K: 1), (Lo: $108F; Hi: $108F; K: 2), (Lo: $109A; Hi: $109C; K: 2),
    (Lo: $109D; Hi: $109D; K: 1), (Lo: $135D; Hi: $135F; K: 1), (Lo: $1712; Hi: $1714; K: 1),
    (Lo: $1715; Hi: $1715; K: 2), (Lo: $1732; Hi: $1733; K: 1), (Lo: $1734; Hi: $1734; K: 2),
    (Lo: $1752; Hi: $1753; K: 1), (Lo: $1772; Hi: $1773; K: 1), (Lo: $17B4; Hi: $17B5; K: 1),
    (Lo: $17B6; Hi: $17B6; K: 2), (Lo: $17B7; Hi: $17BD; K: 1), (Lo: $17BE; Hi: $17C5; K: 2),
    (Lo: $17C6; Hi: $17C6; K: 1), (Lo: $17C7; Hi: $17C8; K: 2), (Lo: $17C9; Hi: $17D3; K: 1),
    (Lo: $17DD; Hi: $17DD; K: 1), (Lo: $180B; Hi: $180D; K: 1), (Lo: $180F; Hi: $180F; K: 1),
    (Lo: $1885; Hi: $1886; K: 1), (Lo: $18A9; Hi: $18A9; K: 1), (Lo: $1920; Hi: $1922; K: 1),
    (Lo: $1923; Hi: $1926; K: 2), (Lo: $1927; Hi: $1928; K: 1), (Lo: $1929; Hi: $192B; K: 2),
    (Lo: $1930; Hi: $1931; K: 2), (Lo: $1932; Hi: $1932; K: 1), (Lo: $1933; Hi: $1938; K: 2),
    (Lo: $1939; Hi: $193B; K: 1), (Lo: $1A17; Hi: $1A18; K: 1), (Lo: $1A19; Hi: $1A1A; K: 2),
    (Lo: $1A1B; Hi: $1A1B; K: 1), (Lo: $1A55; Hi: $1A55; K: 2), (Lo: $1A56; Hi: $1A56; K: 1),
    (Lo: $1A57; Hi: $1A57; K: 2), (Lo: $1A58; Hi: $1A5E; K: 1), (Lo: $1A60; Hi: $1A60; K: 1),
    (Lo: $1A61; Hi: $1A61; K: 2), (Lo: $1A62; Hi: $1A62; K: 1), (Lo: $1A63; Hi: $1A64; K: 2),
    (Lo: $1A65; Hi: $1A6C; K: 1), (Lo: $1A6D; Hi: $1A72; K: 2), (Lo: $1A73; Hi: $1A7C; K: 1),
    (Lo: $1A7F; Hi: $1A7F; K: 1), (Lo: $1AB0; Hi: $1ACE; K: 1), (Lo: $1B00; Hi: $1B03; K: 1),
    (Lo: $1B04; Hi: $1B04; K: 2), (Lo: $1B34; Hi: $1B34; K: 1), (Lo: $1B35; Hi: $1B35; K: 2),
    (Lo: $1B36; Hi: $1B3A; K: 1), (Lo: $1B3B; Hi: $1B3B; K: 2), (Lo: $1B3C; Hi: $1B3C; K: 1),
    (Lo: $1B3D; Hi: $1B41; K: 2), (Lo: $1B42; Hi: $1B42; K: 1), (Lo: $1B43; Hi: $1B44; K: 2),
    (Lo: $1B6B; Hi: $1B73; K: 1), (Lo: $1B80; Hi: $1B81; K: 1), (Lo: $1B82; Hi: $1B82; K: 2),
    (Lo: $1BA1; Hi: $1BA1; K: 2), (Lo: $1BA2; Hi: $1BA5; K: 1), (Lo: $1BA6; Hi: $1BA7; K: 2),
    (Lo: $1BA8; Hi: $1BA9; K: 1), (Lo: $1BAA; Hi: $1BAA; K: 2), (Lo: $1BAB; Hi: $1BAD; K: 1),
    (Lo: $1BE6; Hi: $1BE6; K: 1), (Lo: $1BE7; Hi: $1BE7; K: 2), (Lo: $1BE8; Hi: $1BE9; K: 1),
    (Lo: $1BEA; Hi: $1BEC; K: 2), (Lo: $1BED; Hi: $1BED; K: 1), (Lo: $1BEE; Hi: $1BEE; K: 2),
    (Lo: $1BEF; Hi: $1BF1; K: 1), (Lo: $1BF2; Hi: $1BF3; K: 2), (Lo: $1C24; Hi: $1C2B; K: 2),
    (Lo: $1C2C; Hi: $1C33; K: 1), (Lo: $1C34; Hi: $1C35; K: 2), (Lo: $1C36; Hi: $1C37; K: 1),
    (Lo: $1CD0; Hi: $1CD2; K: 1), (Lo: $1CD4; Hi: $1CE0; K: 1), (Lo: $1CE1; Hi: $1CE1; K: 2),
    (Lo: $1CE2; Hi: $1CE8; K: 1), (Lo: $1CED; Hi: $1CED; K: 1), (Lo: $1CF4; Hi: $1CF4; K: 1),
    (Lo: $1CF7; Hi: $1CF7; K: 2), (Lo: $1CF8; Hi: $1CF9; K: 1), (Lo: $1DC0; Hi: $1DFF; K: 1),
    (Lo: $20D0; Hi: $20F0; K: 1), (Lo: $2CEF; Hi: $2CF1; K: 1), (Lo: $2D7F; Hi: $2D7F; K: 1),
    (Lo: $2DE0; Hi: $2DFF; K: 1), (Lo: $302A; Hi: $302D; K: 1), (Lo: $302E; Hi: $302F; K: 2),
    (Lo: $3099; Hi: $309A; K: 1), (Lo: $A66F; Hi: $A672; K: 1), (Lo: $A674; Hi: $A67D; K: 1),
    (Lo: $A69E; Hi: $A69F; K: 1), (Lo: $A6F0; Hi: $A6F1; K: 1), (Lo: $A802; Hi: $A802; K: 1),
    (Lo: $A806; Hi: $A806; K: 1), (Lo: $A80B; Hi: $A80B; K: 1), (Lo: $A823; Hi: $A824; K: 2),
    (Lo: $A825; Hi: $A826; K: 1), (Lo: $A827; Hi: $A827; K: 2), (Lo: $A82C; Hi: $A82C; K: 1),
    (Lo: $A880; Hi: $A881; K: 2), (Lo: $A8B4; Hi: $A8C3; K: 2), (Lo: $A8C4; Hi: $A8C5; K: 1),
    (Lo: $A8E0; Hi: $A8F1; K: 1), (Lo: $A8FF; Hi: $A8FF; K: 1), (Lo: $A926; Hi: $A92D; K: 1),
    (Lo: $A947; Hi: $A951; K: 1), (Lo: $A952; Hi: $A953; K: 2), (Lo: $A980; Hi: $A982; K: 1),
    (Lo: $A983; Hi: $A983; K: 2), (Lo: $A9B3; Hi: $A9B3; K: 1), (Lo: $A9B4; Hi: $A9B5; K: 2),
    (Lo: $A9B6; Hi: $A9B9; K: 1), (Lo: $A9BA; Hi: $A9BB; K: 2), (Lo: $A9BC; Hi: $A9BD; K: 1),
    (Lo: $A9BE; Hi: $A9C0; K: 2), (Lo: $A9E5; Hi: $A9E5; K: 1), (Lo: $AA29; Hi: $AA2E; K: 1),
    (Lo: $AA2F; Hi: $AA30; K: 2), (Lo: $AA31; Hi: $AA32; K: 1), (Lo: $AA33; Hi: $AA34; K: 2),
    (Lo: $AA35; Hi: $AA36; K: 1), (Lo: $AA43; Hi: $AA43; K: 1), (Lo: $AA4C; Hi: $AA4C; K: 1),
    (Lo: $AA4D; Hi: $AA4D; K: 2), (Lo: $AA7B; Hi: $AA7B; K: 2), (Lo: $AA7C; Hi: $AA7C; K: 1),
    (Lo: $AA7D; Hi: $AA7D; K: 2), (Lo: $AAB0; Hi: $AAB0; K: 1), (Lo: $AAB2; Hi: $AAB4; K: 1),
    (Lo: $AAB7; Hi: $AAB8; K: 1), (Lo: $AABE; Hi: $AABF; K: 1), (Lo: $AAC1; Hi: $AAC1; K: 1),
    (Lo: $AAEB; Hi: $AAEB; K: 2), (Lo: $AAEC; Hi: $AAED; K: 1), (Lo: $AAEE; Hi: $AAEF; K: 2),
    (Lo: $AAF5; Hi: $AAF5; K: 2), (Lo: $AAF6; Hi: $AAF6; K: 1), (Lo: $ABE3; Hi: $ABE4; K: 2),
    (Lo: $ABE5; Hi: $ABE5; K: 1), (Lo: $ABE6; Hi: $ABE7; K: 2), (Lo: $ABE8; Hi: $ABE8; K: 1),
    (Lo: $ABE9; Hi: $ABEA; K: 2), (Lo: $ABEC; Hi: $ABEC; K: 2), (Lo: $ABED; Hi: $ABED; K: 1),
    (Lo: $FB1E; Hi: $FB1E; K: 1), (Lo: $FE00; Hi: $FE0F; K: 1), (Lo: $FE20; Hi: $FE2F; K: 1),
    (Lo: $101FD; Hi: $101FD; K: 1), (Lo: $102E0; Hi: $102E0; K: 1), (Lo: $10376; Hi: $1037A; K: 1),
    (Lo: $10A01; Hi: $10A03; K: 1), (Lo: $10A05; Hi: $10A06; K: 1), (Lo: $10A0C; Hi: $10A0F; K: 1),
    (Lo: $10A38; Hi: $10A3A; K: 1), (Lo: $10A3F; Hi: $10A3F; K: 1), (Lo: $10AE5; Hi: $10AE6; K: 1),
    (Lo: $10D24; Hi: $10D27; K: 1), (Lo: $10EAB; Hi: $10EAC; K: 1), (Lo: $10EFD; Hi: $10EFF; K: 1),
    (Lo: $10F46; Hi: $10F50; K: 1), (Lo: $10F82; Hi: $10F85; K: 1), (Lo: $11000; Hi: $11000; K: 2),
    (Lo: $11001; Hi: $11001; K: 1), (Lo: $11002; Hi: $11002; K: 2), (Lo: $11038; Hi: $11046; K: 1),
    (Lo: $11070; Hi: $11070; K: 1), (Lo: $11073; Hi: $11074; K: 1), (Lo: $1107F; Hi: $11081; K: 1),
    (Lo: $11082; Hi: $11082; K: 2), (Lo: $110B0; Hi: $110B2; K: 2), (Lo: $110B3; Hi: $110B6; K: 1),
    (Lo: $110B7; Hi: $110B8; K: 2), (Lo: $110B9; Hi: $110BA; K: 1), (Lo: $110C2; Hi: $110C2; K: 1),
    (Lo: $11100; Hi: $11102; K: 1), (Lo: $11127; Hi: $1112B; K: 1), (Lo: $1112C; Hi: $1112C; K: 2),
    (Lo: $1112D; Hi: $11134; K: 1), (Lo: $11145; Hi: $11146; K: 2), (Lo: $11173; Hi: $11173; K: 1),
    (Lo: $11180; Hi: $11181; K: 1), (Lo: $11182; Hi: $11182; K: 2), (Lo: $111B3; Hi: $111B5; K: 2),
    (Lo: $111B6; Hi: $111BE; K: 1), (Lo: $111BF; Hi: $111C0; K: 2), (Lo: $111C9; Hi: $111CC; K: 1),
    (Lo: $111CE; Hi: $111CE; K: 2), (Lo: $111CF; Hi: $111CF; K: 1), (Lo: $1122C; Hi: $1122E; K: 2),
    (Lo: $1122F; Hi: $11231; K: 1), (Lo: $11232; Hi: $11233; K: 2), (Lo: $11234; Hi: $11234; K: 1),
    (Lo: $11235; Hi: $11235; K: 2), (Lo: $11236; Hi: $11237; K: 1), (Lo: $1123E; Hi: $1123E; K: 1),
    (Lo: $11241; Hi: $11241; K: 1), (Lo: $112DF; Hi: $112DF; K: 1), (Lo: $112E0; Hi: $112E2; K: 2),
    (Lo: $112E3; Hi: $112EA; K: 1), (Lo: $11300; Hi: $11301; K: 1), (Lo: $11302; Hi: $11303; K: 2),
    (Lo: $1133B; Hi: $1133C; K: 1), (Lo: $1133E; Hi: $1133F; K: 2), (Lo: $11340; Hi: $11340; K: 1),
    (Lo: $11341; Hi: $11344; K: 2), (Lo: $11347; Hi: $11348; K: 2), (Lo: $1134B; Hi: $1134D; K: 2),
    (Lo: $11357; Hi: $11357; K: 2), (Lo: $11362; Hi: $11363; K: 2), (Lo: $11366; Hi: $1136C; K: 1),
    (Lo: $11370; Hi: $11374; K: 1), (Lo: $11435; Hi: $11437; K: 2), (Lo: $11438; Hi: $1143F; K: 1),
    (Lo: $11440; Hi: $11441; K: 2), (Lo: $11442; Hi: $11444; K: 1), (Lo: $11445; Hi: $11445; K: 2),
    (Lo: $11446; Hi: $11446; K: 1), (Lo: $1145E; Hi: $1145E; K: 1), (Lo: $114B0; Hi: $114B2; K: 2),
    (Lo: $114B3; Hi: $114B8; K: 1), (Lo: $114B9; Hi: $114B9; K: 2), (Lo: $114BA; Hi: $114BA; K: 1),
    (Lo: $114BB; Hi: $114BE; K: 2), (Lo: $114BF; Hi: $114C0; K: 1), (Lo: $114C1; Hi: $114C1; K: 2),
    (Lo: $114C2; Hi: $114C3; K: 1), (Lo: $115AF; Hi: $115B1; K: 2), (Lo: $115B2; Hi: $115B5; K: 1),
    (Lo: $115B8; Hi: $115BB; K: 2), (Lo: $115BC; Hi: $115BD; K: 1), (Lo: $115BE; Hi: $115BE; K: 2),
    (Lo: $115BF; Hi: $115C0; K: 1), (Lo: $115DC; Hi: $115DD; K: 1), (Lo: $11630; Hi: $11632; K: 2),
    (Lo: $11633; Hi: $1163A; K: 1), (Lo: $1163B; Hi: $1163C; K: 2), (Lo: $1163D; Hi: $1163D; K: 1),
    (Lo: $1163E; Hi: $1163E; K: 2), (Lo: $1163F; Hi: $11640; K: 1), (Lo: $116AB; Hi: $116AB; K: 1),
    (Lo: $116AC; Hi: $116AC; K: 2), (Lo: $116AD; Hi: $116AD; K: 1), (Lo: $116AE; Hi: $116AF; K: 2),
    (Lo: $116B0; Hi: $116B5; K: 1), (Lo: $116B6; Hi: $116B6; K: 2), (Lo: $116B7; Hi: $116B7; K: 1),
    (Lo: $1171D; Hi: $1171F; K: 1), (Lo: $11720; Hi: $11721; K: 2), (Lo: $11722; Hi: $11725; K: 1),
    (Lo: $11726; Hi: $11726; K: 2), (Lo: $11727; Hi: $1172B; K: 1), (Lo: $1182C; Hi: $1182E; K: 2),
    (Lo: $1182F; Hi: $11837; K: 1), (Lo: $11838; Hi: $11838; K: 2), (Lo: $11839; Hi: $1183A; K: 1),
    (Lo: $11930; Hi: $11935; K: 2), (Lo: $11937; Hi: $11938; K: 2), (Lo: $1193B; Hi: $1193C; K: 1),
    (Lo: $1193D; Hi: $1193D; K: 2), (Lo: $1193E; Hi: $1193E; K: 1), (Lo: $11940; Hi: $11940; K: 2),
    (Lo: $11942; Hi: $11942; K: 2), (Lo: $11943; Hi: $11943; K: 1), (Lo: $119D1; Hi: $119D3; K: 2),
    (Lo: $119D4; Hi: $119D7; K: 1), (Lo: $119DA; Hi: $119DB; K: 1), (Lo: $119DC; Hi: $119DF; K: 2),
    (Lo: $119E0; Hi: $119E0; K: 1), (Lo: $119E4; Hi: $119E4; K: 2), (Lo: $11A01; Hi: $11A0A; K: 1),
    (Lo: $11A33; Hi: $11A38; K: 1), (Lo: $11A39; Hi: $11A39; K: 2), (Lo: $11A3B; Hi: $11A3E; K: 1),
    (Lo: $11A47; Hi: $11A47; K: 1), (Lo: $11A51; Hi: $11A56; K: 1), (Lo: $11A57; Hi: $11A58; K: 2),
    (Lo: $11A59; Hi: $11A5B; K: 1), (Lo: $11A8A; Hi: $11A96; K: 1), (Lo: $11A97; Hi: $11A97; K: 2),
    (Lo: $11A98; Hi: $11A99; K: 1), (Lo: $11C2F; Hi: $11C2F; K: 2), (Lo: $11C30; Hi: $11C36; K: 1),
    (Lo: $11C38; Hi: $11C3D; K: 1), (Lo: $11C3E; Hi: $11C3E; K: 2), (Lo: $11C3F; Hi: $11C3F; K: 1),
    (Lo: $11C92; Hi: $11CA7; K: 1), (Lo: $11CA9; Hi: $11CA9; K: 2), (Lo: $11CAA; Hi: $11CB0; K: 1),
    (Lo: $11CB1; Hi: $11CB1; K: 2), (Lo: $11CB2; Hi: $11CB3; K: 1), (Lo: $11CB4; Hi: $11CB4; K: 2),
    (Lo: $11CB5; Hi: $11CB6; K: 1), (Lo: $11D31; Hi: $11D36; K: 1), (Lo: $11D3A; Hi: $11D3A; K: 1),
    (Lo: $11D3C; Hi: $11D3D; K: 1), (Lo: $11D3F; Hi: $11D45; K: 1), (Lo: $11D47; Hi: $11D47; K: 1),
    (Lo: $11D8A; Hi: $11D8E; K: 2), (Lo: $11D90; Hi: $11D91; K: 1), (Lo: $11D93; Hi: $11D94; K: 2),
    (Lo: $11D95; Hi: $11D95; K: 1), (Lo: $11D96; Hi: $11D96; K: 2), (Lo: $11D97; Hi: $11D97; K: 1),
    (Lo: $11EF3; Hi: $11EF4; K: 1), (Lo: $11EF5; Hi: $11EF6; K: 2), (Lo: $11F00; Hi: $11F01; K: 1),
    (Lo: $11F03; Hi: $11F03; K: 2), (Lo: $11F34; Hi: $11F35; K: 2), (Lo: $11F36; Hi: $11F3A; K: 1),
    (Lo: $11F3E; Hi: $11F3F; K: 2), (Lo: $11F40; Hi: $11F40; K: 1), (Lo: $11F41; Hi: $11F41; K: 2),
    (Lo: $11F42; Hi: $11F42; K: 1), (Lo: $13440; Hi: $13440; K: 1), (Lo: $13447; Hi: $13455; K: 1),
    (Lo: $16AF0; Hi: $16AF4; K: 1), (Lo: $16B30; Hi: $16B36; K: 1), (Lo: $16F4F; Hi: $16F4F; K: 1),
    (Lo: $16F51; Hi: $16F87; K: 2), (Lo: $16F8F; Hi: $16F92; K: 1), (Lo: $16FE4; Hi: $16FE4; K: 1),
    (Lo: $16FF0; Hi: $16FF1; K: 2), (Lo: $1BC9D; Hi: $1BC9E; K: 1), (Lo: $1CF00; Hi: $1CF2D; K: 1),
    (Lo: $1CF30; Hi: $1CF46; K: 1), (Lo: $1D165; Hi: $1D166; K: 2), (Lo: $1D167; Hi: $1D169; K: 1),
    (Lo: $1D16D; Hi: $1D172; K: 2), (Lo: $1D17B; Hi: $1D182; K: 1), (Lo: $1D185; Hi: $1D18B; K: 1),
    (Lo: $1D1AA; Hi: $1D1AD; K: 1), (Lo: $1D242; Hi: $1D244; K: 1), (Lo: $1DA00; Hi: $1DA36; K: 1),
    (Lo: $1DA3B; Hi: $1DA6C; K: 1), (Lo: $1DA75; Hi: $1DA75; K: 1), (Lo: $1DA84; Hi: $1DA84; K: 1),
    (Lo: $1DA9B; Hi: $1DA9F; K: 1), (Lo: $1DAA1; Hi: $1DAAF; K: 1), (Lo: $1E000; Hi: $1E006; K: 1),
    (Lo: $1E008; Hi: $1E018; K: 1), (Lo: $1E01B; Hi: $1E021; K: 1), (Lo: $1E023; Hi: $1E024; K: 1),
    (Lo: $1E026; Hi: $1E02A; K: 1), (Lo: $1E08F; Hi: $1E08F; K: 1), (Lo: $1E130; Hi: $1E136; K: 1),
    (Lo: $1E2AE; Hi: $1E2AE; K: 1), (Lo: $1E2EC; Hi: $1E2EF; K: 1), (Lo: $1E4EC; Hi: $1E4EF; K: 1),
    (Lo: $1E8D0; Hi: $1E8D6; K: 1), (Lo: $1E944; Hi: $1E94A; K: 1), (Lo: $E0100; Hi: $E01EF; K: 1));

function Find(const T: array of TGcRange; C: Cardinal): Integer;
var
  A, B, M: Integer;
begin
  Result := 0;
  A := 0;
  B := High(T);
  while A <= B do
  begin
    M := (A + B) div 2;
    if C < T[M].Lo then B := M - 1
    else if C > T[M].Hi then A := M + 1
    else
    begin
      Result := T[M].K;
      Exit;
    end;
  end;
end;

function GraphCode(C: Cardinal): Integer;
begin
  if (C >= $AC00) and (C <= $D7A3) then
  begin
    if (C - $AC00) mod 28 = 0 then Result := gcLV else Result := gcLVT;
  end
  else Result := Find(GcGraph, C);
end;

function TxGraphemeBreak(C: Cardinal): Integer;
begin
  Result := GraphCode(C) and 15;
end;

function TxExtPict(C: Cardinal): Boolean;
begin
  Result := (GraphCode(C) and 16) <> 0;
end;

function TxInCB(C: Cardinal): Integer;
begin
  Result := (GraphCode(C) shr 5) and 3;
end;

function TxMarkKind(C: Cardinal): Integer;
begin
  Result := Find(GcMarks, C);
end;

function TxCodeAt(const S: UnicodeString; I: Integer; out Units: Integer): Cardinal;
var
  C2: Cardinal;
begin
  Units := 1;
  Result := 0;
  if (I < 1) or (I > Length(S)) then Exit;
  Result := Ord(S[I]);
  if (Result >= $D800) and (Result <= $DBFF) and (I < Length(S)) then
  begin
    C2 := Ord(S[I + 1]);
    if (C2 >= $DC00) and (C2 <= $DFFF) then
    begin
      Result := $10000 + ((Result - $D800) shl 10) + (C2 - $DC00);
      Units := 2;
    end;
  end;
end;

(* the cluster state machine: True when there is a boundary between the
   previous code point and C *)
type
  TGcState = record
    Prev: Integer;      (* the previous code point's break value, -1 at the start *)
    RICount: Integer;   (* regional indicators in a row before C *)
    Pict: Integer;      (* GB11: 1 after ExtPict Extend*, 2 after its ZWJ *)
    InCB: Integer;      (* GB9c: 1 after a consonant (Extend / Linker)*, 2 after a linker there too *)
  end;

function Breaks(var St: TGcState; C: Cardinal): Boolean;
var
  B, IC: Integer;
  EP: Boolean;
begin
  B := TxGraphemeBreak(C);
  EP := TxExtPict(C);
  IC := TxInCB(C);
  if St.Prev < 0 then Result := True (* GB1 *)
  else if (St.Prev = gcCR) and (B = gcLF) then Result := False (* GB3 *)
  else if St.Prev in [gcCR, gcLF, gcControl] then Result := True (* GB4 *)
  else if B in [gcCR, gcLF, gcControl] then Result := True (* GB5 *)
  else if (St.Prev = gcL) and (B in [gcL, gcV, gcLV, gcLVT]) then Result := False (* GB6 *)
  else if (St.Prev in [gcLV, gcV]) and (B in [gcV, gcT]) then Result := False (* GB7 *)
  else if (St.Prev in [gcLVT, gcT]) and (B = gcT) then Result := False (* GB8 *)
  else if B in [gcExtend, gcZWJ] then Result := False (* GB9 *)
  else if B = gcSpacingMark then Result := False (* GB9a *)
  else if St.Prev = gcPrepend then Result := False (* GB9b *)
  else if (IC = 2) and (St.InCB = 2) then Result := False (* GB9c *)
  else if (St.Pict = 2) and EP then Result := False (* GB11 *)
  else if (St.Prev = gcRI) and (B = gcRI) and Odd(St.RICount) then Result := False (* GB12, GB13 *)
  else Result := True; (* GB999 *)
  (* the state after C *)
  if B = gcRI then Inc(St.RICount) else St.RICount := 0;
  if EP then St.Pict := 1
  else if (St.Pict = 1) and (B = gcExtend) then St.Pict := 1
  else if (St.Pict = 1) and (B = gcZWJ) then St.Pict := 2
  else St.Pict := 0;
  if IC = 2 then St.InCB := 1
  else if (St.InCB >= 1) and (IC = 1) then St.InCB := 2
  else if (St.InCB >= 1) and ((IC = 3) or (B = gcZWJ)) then (* stays *)
  else St.InCB := 0;
  St.Prev := B;
end;

procedure TxGraphemeBounds(const S: UnicodeString; out B: TTxBoolArray);
var
  I, U, N: Integer;
  St: TGcState;
  C: Cardinal;
begin
  N := Length(S);
  SetLength(B, N + 1);
  for I := 0 to N do B[I] := False;
  St.Prev := -1;
  St.RICount := 0;
  St.Pict := 0;
  St.InCB := 0;
  I := 1;
  while I <= N do
  begin
    C := TxCodeAt(S, I, U);
    B[I - 1] := Breaks(St, C);
    Inc(I, U);
  end;
  B[N] := True;
end;

function TxNextGrapheme(const S: UnicodeString; I: Integer): Integer;
var
  B: TTxBoolArray;
begin
  if I >= Length(S) then
  begin
    Result := Length(S);
    Exit;
  end;
  if I < 0 then I := 0;
  TxGraphemeBounds(S, B);
  Result := I + 1;
  while (Result < Length(S)) and not B[Result] do Inc(Result);
end;

function TxPrevGrapheme(const S: UnicodeString; I: Integer): Integer;
var
  B: TTxBoolArray;
begin
  if I > Length(S) then I := Length(S);
  if I <= 0 then
  begin
    Result := 0;
    Exit;
  end;
  TxGraphemeBounds(S, B);
  Result := I - 1;
  while (Result > 0) and not B[Result] do Dec(Result);
end;

(* an emoji-like cluster (deleted whole by Backspace) *)
function WholeCluster(const S: UnicodeString; A, Z: Integer): Boolean;
var
  I, U: Integer;
  C: Cardinal;
begin
  Result := False;
  I := A + 1;
  while I <= Z do
  begin
    C := TxCodeAt(S, I, U);
    if TxExtPict(C) or (TxGraphemeBreak(C) in [gcRI, gcCR, gcZWJ]) or ((C >= $FE00) and (C <= $FE0F)) or
      ((C >= $E0100) and (C <= $E01EF)) or ((C >= $1F3FB) and (C <= $1F3FF)) or (C = $20E3) or
      ((C >= $E0020) and (C <= $E007F)) then
    begin
      Result := True;
      Exit;
    end;
    Inc(I, U);
  end;
end;

function TxBackspaceStart(const S: UnicodeString; I: Integer): Integer;
var
  P: Integer;
begin
  if I > Length(S) then I := Length(S);
  if I <= 0 then
  begin
    Result := 0;
    Exit;
  end;
  P := TxPrevGrapheme(S, I);
  if WholeCluster(S, P, I) then
  begin
    Result := P;
    Exit;
  end;
  (* the last code point *)
  Result := I - 1;
  if (Result > P) and (Ord(S[Result + 1]) >= $DC00) and (Ord(S[Result + 1]) <= $DFFF) and
    (Ord(S[Result]) >= $D800) and (Ord(S[Result]) <= $DBFF) then Dec(Result);
  if Result < P then Result := P;
end;

function TxDeleteEnd(const S: UnicodeString; I: Integer): Integer;
begin
  Result := TxNextGrapheme(S, I);
end;

end.
