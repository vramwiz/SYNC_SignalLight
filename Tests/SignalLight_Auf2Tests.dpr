program SignalLight_Auf2Tests;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only

// 本番AUF2を読み込み、登録項目、点灯状態、画素の決定性を検査する。

{$APPTYPE CONSOLE}
{$POINTERMATH ON}

uses
  System.SysUtils, System.Math, System.Hash, Winapi.Windows, Vcl.Imaging.pngimage,
  AviUtl2FilterTypes in '..\Source\Lib\AviUtl2FilterTypes.pas';

type
  TInitialize = function(Version: Cardinal): Byte; cdecl;
  TRequired = function: Cardinal; cdecl;
  TUninitialize = procedure; cdecl;
  TGetTable = function: PFILTER_PLUGIN_TABLE; cdecl;
  TItemHeader = record ItemType, Name: PWideChar end;
  PItemHeader = ^TItemHeader;
  PHideRule = ^TFILTER_ITEM_HIDE_RULE;
  PSelectItem = ^TFILTER_ITEM_SELECT_ITEM;
  PItems = ^TItems;
  TItems = array[0..99] of Pointer;
  TTestImage = record
    Width, Height: Integer;
    Data: TBytes;
  end;

var
  Plugin: PFILTER_PLUGIN_TABLE;
  Video: TFILTER_PROC_VIDEO;
  Obj: TOBJECT_INFO;
  Param: TOBJECT_IMAGE_PARAM;
  Image: TTestImage;
  ReadInput: Boolean;
  FirstSession, SecondSession: Pointer;
  ImageDirectory: string;

procedure Check(Condition: Boolean; const Message: string);
begin
  if not Condition then
    raise Exception.Create(Message);
end;

procedure Capture(Data: PPIXEL_RGBA; W, H: Integer); cdecl;
begin
  if (Data = nil) or (W < 1) or (H < 1) or (W > 8192) or (H > 8192) then Exit;
  Image.Width := W;
  Image.Height := H;
  SetLength(Image.Data, W * H * SizeOf(TPIXEL_RGBA));
  Move(Data^, Image.Data[0], Length(Image.Data));
end;

procedure GetImageData(Data: PPIXEL_RGBA); cdecl;
begin
  ReadInput := True;
end;

function FindItem(const Name, ItemType: string): Pointer;
var
  I: Integer;
  Item: PItemHeader;
begin
  for I := 0 to 99 do
  begin
    Item := PItems(Plugin^.Items)^[I];
    if Item = nil then Break;
    if string(Item^.Name) = Name then
    begin
      Check(string(Item^.ItemType) = ItemType, 'Incorrect type for ' + Name);
      Exit(Item);
    end;
  end;
  raise Exception.Create('Missing item ' + Name);
end;

function Track(const Name: string): PFILTER_ITEM_TRACK;
begin
  Result := FindItem(Name, 'track');
end;

function Choice(const Name: string): PFILTER_ITEM_SELECT;
begin
  Result := FindItem(Name, 'select');
end;

function Toggle(const Name: string): PFILTER_ITEM_CHECK;
begin
  Result := FindItem(Name, 'check');
end;

function Pixel(X, Y: Integer): TPIXEL_RGBA;
begin
  X := X + Image.Width div 2;
  Y := Y + Image.Height div 2;
  Check((X >= 0) and (X < Image.Width) and (Y >= 0) and (Y < Image.Height),
    'Sample outside the generated image');
  Result := PPIXEL_RGBA(@Image.Data[(Y * Image.Width + X) * SizeOf(TPIXEL_RGBA)])^;
end;

procedure Render(Seconds: Double);
var
  PreviousParam: TOBJECT_IMAGE_PARAM;
begin
  Obj.Time := Seconds;
  PreviousParam := Param;
  Image.Width := 0;
  ReadInput := False;
  Check(Plugin^.Func_Proc_Video(@Video) = 1, 'Video callback failed at ' + FloatToStr(Seconds));
  Check(Image.Width > 0, 'Video callback did not submit an image');
  Check(not ReadInput, 'Media object read a host input image');
  Check(CompareMem(@PreviousParam, @Param, SizeOf(Param)), 'Host transform was changed');
end;

function Snapshot(Seconds: Double): string;
var Hash: THashSHA2;
begin
  Render(Seconds);
  Hash := THashSHA2.Create;
  Hash.Update(Image.Data);
  Result := IntToStr(Image.Width) + 'x' + IntToStr(Image.Height) + ' ' + Hash.HashAsString;
end;

procedure SaveFrame(const Name: string);
var
  PNG: TPngImage;
  X, Y: Integer;
  Row: PByte;
  P: PPIXEL_RGBA;
begin
  PNG := TPngImage.CreateBlank(COLOR_RGBALPHA, 8, Image.Width, Image.Height);
  try
    for Y := 0 to Image.Height - 1 do
    begin
      Row := PNG.Scanline[Y];
      P := PPIXEL_RGBA(@Image.Data[Y * Image.Width * SizeOf(TPIXEL_RGBA)]);
      for X := 0 to Image.Width - 1 do
      begin
        Row[3 * X] := P^.B;
        Row[3 * X + 1] := P^.G;
        Row[3 * X + 2] := P^.R;
        PNG.AlphaScanline[Y]^[X] := P^.A;
        Inc(P);
      end;
    end;
    PNG.SaveToFile(ImageDirectory + Name + '.png');
  finally
    PNG.Free;
  end;
end;

procedure CheckWaitBars(OnTopLens: Boolean; Expected: Integer);
const
  COLUMNS: array[0..1] of Integer = (-27, 26);
var
  X, Y, CenterY, I: Integer;
  P: TPIXEL_RGBA;
  Lit: Boolean;
begin
  if OnTopLens then
    CenterY := -42
  else
    CenterY := 42;
  for X in COLUMNS do
    for I := 0 to 9 do
    begin
      Y := Round(CenterY + (4.5 - I) * 4.85 - 0.5);
      P := Pixel(X, Y);
      if OnTopLens then
        Lit := (P.G > 130) and (P.G > P.R + 70) and (P.B > 110)
      else
        Lit := (P.R > 145) and (P.R > P.G + 75);
      Check(Lit = (I < Expected), Format('Countdown mismatch at pixel (%d, %d)', [X, Y]));
    end;
end;

procedure CheckRegistration;
const
  KINDS: array[0..4] of string = (
    '車両用横型', '車両用縦型', '歩行者信号1', '歩行者信号2', 'レース用');
  START_PHASES: array[0..2] of string = ('赤', '青', '黄色');
  DURATIONS: array[0..2] of string = (
    '赤点灯時間', '青点灯時間', '黄点灯時間');
  DEFAULT_DURATIONS: array[0..2] of Integer = (3, 3, 1);
var
  GroupIndex, I: Integer;
  Item: PItemHeader;
  Option: PSelectItem;
  HideRule: PHideRule;
begin
  Check(Plugin <> nil, 'Missing filter table');
  Check(Plugin^.Flag = FILTER_FLAG_VIDEO or FILTER_FLAG_INPUT or FILTER_FLAG_USERDATA,
    'Incorrect media object flags');
  Check((string(Plugin^.Name) = '交通信号') and (string(Plugin^.Label_) = 'SYNC'),
    'Incorrect registration name or label');
  Check(Assigned(Plugin^.Func_Create) and Assigned(Plugin^.Func_Destroy) and
    Assigned(Plugin^.Func_Proc_Video) and not Assigned(Plugin^.Func_Proc_Audio),
    'Incorrect callbacks');
  GroupIndex := -1;
  for I := 0 to 29 do
  begin
    Item := PItems(Plugin^.Items)^[I];
    Check(Item <> nil, 'Premature end of parameter table');
    Check(string(Item^.Name) <> '待ち時間表示器', 'Legacy countdown checkbox is still visible');
    if string(Item^.ItemType) = 'group' then
      GroupIndex := I;
    case I of
      5..9: Check(GroupIndex = 4, 'Appearance group mismatch');
      11..12: Check(GroupIndex = 10, 'Accessories group mismatch');
      14..21: Check(GroupIndex = 13, 'Sequence group mismatch');
      23..29: Check(GroupIndex = 22, 'Race group mismatch');
    end;
  end;
  for I := 30 to 48 do
  begin
    HideRule := PItems(Plugin^.Items)^[I];
    Check(HideRule <> nil, 'Missing setting visibility rule');
    Check((string(HideRule^.ItemType) = 'hiderule') and
      (string(HideRule^.ConditionName) = '種類') and (HideRule^.ConditionValue = 4) and
      (HideRule^.ConditionOperator = Ord(I <= 37)), 'Incorrect setting visibility rule');
  end;
  Check(PItems(Plugin^.Items)^[49] = nil, 'Parameter table not terminated');
  Check(Choice('種類')^.Value = 0, 'Incorrect default signal');
  Option := PSelectItem(Choice('種類')^.List);
  for I := Low(KINDS) to High(KINDS) do
  begin
    Check((string(Option^.Name) = KINDS[I]) and (Option^.Value = I),
      'Incorrect signal kind ' + KINDS[I]);
    Inc(Option);
  end;
  Check(Option^.Name = nil, 'Signal kind list not terminated');
  Check(Choice('初期信号状態')^.Value = 1, 'Incorrect initial phase');
  Option := PSelectItem(Choice('初期信号状態')^.List);
  for I := Low(START_PHASES) to High(START_PHASES) do
  begin
    Check((string(Option^.Name) = START_PHASES[I]) and (Option^.Value = I),
      'Incorrect initial phase option ' + START_PHASES[I]);
    Inc(Option);
  end;
  Check(Option^.Name = nil, 'Initial phase list not terminated');
  Check(Track('専用拡大率 (%)')^.Value = 100, 'Incorrect default zoom');
  with Track('時間帯')^ do
    Check((Value = 12) and (S = 0) and (E = 24) and SameValue(Step, 0.01),
      'Incorrect time of day track');
  for I := Low(DURATIONS) to High(DURATIONS) do
    with Track(DURATIONS[I])^ do
      Check((Value = DEFAULT_DURATIONS[I]) and (S = 0) and SameValue(Step, 0.01),
        'Incorrect duration ' + DURATIONS[I]);
  with Track('時間オフセット')^ do
    Check((Value = 0) and (S = 0) and (E = 10) and SameValue(Step, 0.01), 'Incorrect offset track');
  with Track('点滅速度')^ do
    Check((Value = 0.5) and (S = 0) and SameValue(Step, 0.01), 'Incorrect blink speed track');
  with Track('点滅回数')^ do
    Check((Value = 3) and (S = 0) and (Step = 1), 'Incorrect blink count track');
  Check((Toggle('遮光フード')^.Value = 1) and (Toggle('支柱')^.Value = 1) and
    (Toggle('シーケンス繰り返し')^.Value = 1),
    'Incorrect checkbox defaults');
  with Track('スタート灯の列数')^ do
    Check((Value = 5) and (S = 1) and (E = 5) and (Step = 1), 'Incorrect start lights column track');
  with Track('赤の点灯列数')^ do
    Check((Value = 0) and (S = 0) and (E = 5) and (Step = 1), 'Incorrect red count track');
  with Track('ピット出口の状態')^ do
    Check((Value = 0) and (S = 0) and (E = 2) and (Step = 1), 'Incorrect pit exit track');
  Check(Toggle('ピット出口灯を表示')^.Value = 0, 'Pit exit lights should be optional');
end;

procedure CheckSequenceAndDrawing;
var
  DefaultInitial, DefaultYellow, DefaultRed: string;
  Red, Green, Yellow, Initial, BlinkOn, BlinkOff, Other, Night, Noon, Bare: string;
  StandardPedestrian, NightWaitGreen: string;
  StandardBlinkOn, StandardBlinkOff: string;
  ColorItem: PFILTER_ITEM_COLOR;
  OriginalWidth, OriginalHeight: Integer;
  P: TPIXEL_RGBA;
begin
  DefaultInitial := Snapshot(0);
  DefaultYellow := Snapshot(3);
  DefaultRed := Snapshot(4);
  Check((Snapshot(3.999) = DefaultYellow) and (Snapshot(7) = DefaultInitial),
    'Incorrect default vehicle cycle boundaries');
  Choice('初期信号状態')^.Value := 2;
  Check((Snapshot(0) = DefaultYellow) and (Snapshot(1) = DefaultRed),
    'Yellow option should start the vehicle signal with yellow');

  Choice('初期信号状態')^.Value := 0;
  Track('黄点灯時間')^.Value := 3;
  Red := Snapshot(0);
  P := Pixel(92, 0);
  Check((P.A = 255) and (P.R > P.G + 55) and (Pixel(-92, 0).G < 100),
    'Horizontal default red lamp missing or misplaced');
  Check(Pixel(0, -85).A = 0, 'Default object background should be transparent');
  Check((Pixel(-122, 95).A = 255) and (Pixel(0, 95).A = 0),
    'Horizontal pole must be on the left');
  SaveFrame('01-horizontal-bulb-noon');
  Green := Snapshot(3);
  Check(DefaultInitial = Green, 'Default sequence did not start green');
  P := Pixel(-92, 0);
  Check((P.G > P.R + 45) and (Pixel(92, 0).R < 100), 'Horizontal green lamp misplaced');
  Yellow := Snapshot(6);
  Check((DefaultYellow = Yellow) and (DefaultRed = Red), 'Default yellow must last from 3 to 4 seconds');
  P := Pixel(0, 0);
  Check((P.R > 200) and (P.G > 120) and (P.B < P.G - 55), 'Yellow lamp misplaced');
  Check((Snapshot(9) = Red) and (Snapshot(5.999) = Green) and
    (Snapshot(2.999) = Red) and (Snapshot(7) = Yellow), 'Vehicle boundaries or reverse seek');
  Track('時間オフセット')^.Value := 2;
  Check((Snapshot(0.999) = Red) and (Snapshot(1) = Green), 'Partial-phase offset');
  Track('時間オフセット')^.Value := 8;
  Check((Snapshot(0) = Yellow) and (Snapshot(1) = Red), 'Multi-phase offset');
  Track('時間オフセット')^.Value := -1;
  Check((Snapshot(2.999) = Red) and (Snapshot(3) = Green), 'Offset below zero was not clamped');
  Track('時間オフセット')^.Value := 12;
  Check((Snapshot(1.999) = Red) and (Snapshot(2) = Green), 'Offset above 10 seconds was not clamped');

  Track('赤点灯時間')^.Value := 2;
  Track('時間オフセット')^.Value := 0.5;
  Check((Snapshot(1.499) = Red) and (Snapshot(1.5) = Green), 'Changed duration or offset was not applied');
  Track('赤点灯時間')^.Value := 3;
  Track('時間オフセット')^.Value := 0;
  Check((Snapshot(2.999) = Red) and (Snapshot(3) = Green), 'Restored three-second duration was not applied');

  Choice('初期信号状態')^.Value := 1;
  Toggle('シーケンス繰り返し')^.Value := 0;
  Check((Snapshot(0) = Green) and (Snapshot(3) = Yellow) and
    (Snapshot(6) = Red) and (Snapshot(9) = Green) and (Snapshot(100) = Green),
    'Nonrepeat cycle from green');
  Track('青点灯時間')^.Value := 0;
  Check((Snapshot(0) = Yellow) and (Snapshot(3) = Red) and (Snapshot(6) = Green),
    'Zero durations or stopped initial state');
  Track('赤点灯時間')^.Value := 0;
  Track('黄点灯時間')^.Value := 0;
  Check(Snapshot(100) = Green, 'All zero durations should hold initial lamp');
  Track('赤点灯時間')^.Value := 0.1;
  Track('青点灯時間')^.Value := 0.2;
  Track('黄点灯時間')^.Value := 0.3;
  Choice('初期信号状態')^.Value := 0;
  Check((Snapshot(0.1) = Green) and (Snapshot(0.3) = Yellow), 'Decimal boundary error');
  Track('赤点灯時間')^.Value := 3;
  Track('青点灯時間')^.Value := 3;
  Track('黄点灯時間')^.Value := 3;
  Toggle('シーケンス繰り返し')^.Value := 1;

  Track('時間帯')^.Value := 0;
  Night := Snapshot(0);
  Check((Night <> Red) and (Pixel(92, 56).A > 0), 'Night halo missing');
  SaveFrame('04-horizontal-bulb-night');
  Track('時間帯')^.Value := 24;
  Check(Snapshot(0) = Night, 'Midnight endpoint mismatch');
  Track('時間帯')^.Value := 12;
  Noon := Snapshot(0);
  Check((Noon = Red) and (Pixel(92, 56).A = 0), 'Noon restore or excess halo');
  Track('時間帯')^.Value := 6;
  Check((Snapshot(0) <> Noon) and (Snapshot(0) <> Night), 'Dawn lighting missing');

  Track('時間帯')^.Value := 12;
  Toggle('遮光フード')^.Value := 0;
  Bare := Snapshot(0);
  Check(Bare <> Red, 'Visor checkbox did not affect drawing');
  Toggle('支柱')^.Value := 0;
  Check((Snapshot(0) <> Bare) and (Pixel(92, 0).R > 170), 'Support checkbox or centering');
  Toggle('遮光フード')^.Value := 1;
  Toggle('支柱')^.Value := 1;

  Choice('種類')^.Value := 1;
  Choice('点灯方式')^.Value := 1;
  Track('時間帯')^.Value := 18;
  Check(Snapshot(0) <> Red, 'Vertical LED design missing');
  P := Pixel(0, -85);
  Check((P.R > 190) and (P.R > P.G + 30) and (Pixel(0, 85).G < 100),
    'Vertical red lamp misplaced');
  Render(3);
  P := Pixel(0, 85);
  Check(P.G > P.R + 25, 'Vertical green lamp misplaced');
  Check((Pixel(0, 172).A = 255) and (Pixel(-25, 172).A = 0),
    'Vertical pole must stay centered');
  SaveFrame('02-vertical-led-dusk');
  Check(Snapshot(3) = Snapshot(4.8), 'Vertical signal rendered a countdown');

  Choice('種類')^.Value := 2;
  Track('時間帯')^.Value := 12;
  StandardPedestrian := Snapshot(0);
  Check(Pixel(0, -42).R > Pixel(0, 42).R + 30, 'Pedestrian standing mark missing');
  Check((Pixel(0, 160).A = 255) and (Pixel(-25, 160).A = 0),
    'Pedestrian pole must stay centered');
  CheckWaitBars(False, 0);
  CheckWaitBars(True, 0);
  SaveFrame('07-pedestrian-led-standard');
  Check(Snapshot(1.5) = StandardPedestrian, 'Standard pedestrian signal rendered a countdown');
  Render(3.9);
  Check(Pixel(5, 22).G > 70, 'Standard pedestrian walking mark missing');
  Render(5.999);
  Check(Pixel(5, 22).G > 70, 'Steady green ended early');
  Render(6);
  Check(Pixel(5, 22).G < 70, 'First blink is joined to steady green');
  StandardBlinkOn := Snapshot(6.5);
  StandardBlinkOff := Snapshot(7);
  Check(Pixel(5, 22).G < 70, 'Standard pedestrian blinking state was lost');
  Choice('初期信号状態')^.Value := 2;
  Check((Snapshot(0) = StandardBlinkOn) and (Snapshot(0.5) = StandardBlinkOff),
    'Yellow option should start the standard pedestrian signal with green blinking');
  Choice('初期信号状態')^.Value := 0;

  Choice('種類')^.Value := 3;
  Initial := Snapshot(0);
  Check(Initial <> StandardPedestrian, 'Countdown variant is identical to the standard signal');
  CheckWaitBars(False, 10);
  CheckWaitBars(True, 0);
  Check((Pixel(0, -42).R > Pixel(0, 42).R + 30) and (Pixel(-25, 133).A = 0),
    'Countdown must be integrated into the lower lamp');
  SaveFrame('03-pedestrian-led-stop');
  Render(1.5);
  CheckWaitBars(False, 5);
  SaveFrame('08-pedestrian-led-mid-countdown');
  Render(2.7);
  CheckWaitBars(False, 1);
  Render(2.8);
  CheckWaitBars(False, 0);
  Check(Pixel(0, -42).R > Pixel(0, 42).R + 30, 'Red ended before its countdown reached zero');
  Render(3);
  CheckWaitBars(False, 0);
  CheckWaitBars(True, 10);
  Render(3.9);
  Check(Pixel(5, 22).G > 70, 'Countdown pedestrian walking mark missing');
  CheckWaitBars(False, 0);
  CheckWaitBars(True, 7);
  SaveFrame('06-pedestrian-led-walk');
  Render(5.7);
  CheckWaitBars(True, 1);
  Render(5.8);
  CheckWaitBars(True, 0);
  Check(Pixel(5, 22).G > 70, 'Steady green ended before its countdown reached zero');
  BlinkOn := Snapshot(6.5);
  BlinkOff := Snapshot(7);
  Check((BlinkOn = StandardBlinkOn) and (BlinkOff = StandardBlinkOff),
    'Countdown housing or marks are visible during blinking');
  SaveFrame('09-pedestrian-led-blink-off');
  Check((BlinkOn <> BlinkOff) and (Pixel(5, 22).G < 70), 'Pedestrian blink off failure');
  Check((Snapshot(6) = BlinkOff) and (Snapshot(6.2) = BlinkOff) and
    (Snapshot(9.499) = BlinkOff) and (Snapshot(9.5) = Initial) and
    (Snapshot(6.5) = BlinkOn), 'Pedestrian seek or blink timing');

  // 逆順や別インスタンスを挟んだ描画を、同条件の新しいキャッシュと比較する。
  Toggle('シーケンス繰り返し')^.Value := 0;
  Render(9.5);
  CheckWaitBars(False, 0);
  CheckWaitBars(True, 0);
  Toggle('シーケンス繰り返し')^.Value := 1;
  Video.UserData := SecondSession;
  Check(Snapshot(6) = BlinkOff, 'Fresh session mismatch');
  Track('時間帯')^.Value := 0;
  NightWaitGreen := Snapshot(3.9);
  Render(8.6);
  Render(0.15);
  Check(Snapshot(3.9) = NightWaitGreen, 'Countdown and lamp glow overlap after seeking');
  Choice('種類')^.Value := 0;
  Track('時間帯')^.Value := 18;
  Track('支柱の長さ')^.Value := 90;
  Other := Snapshot(3);
  SaveFrame('05-horizontal-led-dusk');
  ColorItem := FindItem('点灯色の補正', 'color');
  ColorItem^.G := 127;
  Check((Snapshot(3) <> Other) and (Snapshot(3) <> Red), 'Lamp tint was not applied');
  ColorItem^.G := 255;
  Check(Snapshot(3) = Other, 'Lamp patch changed after tint reversal');

  Video.UserData := FirstSession;
  Choice('種類')^.Value := 3;
  Track('時間帯')^.Value := 12;
  Track('支柱の長さ')^.Value := 176;
  Check((Snapshot(6) = BlinkOff) and (Snapshot(0) = Initial), 'Per-object cache was mixed');

  Track('点滅速度')^.Value := 0.25;
  Track('点滅回数')^.Value := 2;
  Check((Snapshot(6) = BlinkOff) and (Snapshot(6.249) = BlinkOff) and
    (Snapshot(6.25) = BlinkOn) and (Snapshot(6.499) = BlinkOn) and
    (Snapshot(6.5) = BlinkOff) and (Snapshot(6.749) = BlinkOff) and
    (Snapshot(6.75) = BlinkOn) and (Snapshot(6.999) = BlinkOn) and
    (Snapshot(7) = BlinkOff) and (Snapshot(7.249) = BlinkOff) and
    (Snapshot(7.25) = Initial), 'Blink speed did not produce two visible 0.25-second on and off sets');
  Track('点滅回数')^.Value := 0;
  Check(Snapshot(6) = Initial, 'Zero blinks should switch directly from green to red');

  Track('点滅速度')^.Value := 0;
  Track('点滅回数')^.Value := 3;
  Check((Snapshot(6) = BlinkOff) and (Snapshot(6.5) = BlinkOn) and
    (Snapshot(7) = BlinkOff) and (Snapshot(7.5) = BlinkOn) and
    (Snapshot(8) = BlinkOff) and (Snapshot(8.5) = BlinkOn) and
    (Snapshot(9) = BlinkOff) and (Snapshot(9.499) = BlinkOff) and (Snapshot(9.5) = Initial),
    'Saved speed zero did not produce three visible 0.50-second on and off sets');
  Track('点滅速度')^.Value := 0.5;
  Track('青点灯時間')^.Value := 0;
  Check((Snapshot(3) = BlinkOn) and (Snapshot(6) = Initial),
    'Blink pause was added without preceding green');
  Track('青点灯時間')^.Value := 3;
  Choice('初期信号状態')^.Value := 2;
  Check((Snapshot(0) = BlinkOn) and (Snapshot(9) = BlinkOff) and (Snapshot(9.5) = BlinkOn),
    'Starting with a blink should only pause after steady green');
  Choice('初期信号状態')^.Value := 0;

  Choice('種類')^.Value := 0;
  Track('支柱の長さ')^.Value := 350;
  Render(0);
  OriginalWidth := Image.Width;
  OriginalHeight := Image.Height;
  Track('専用拡大率 (%)')^.Value := 600;
  Render(0);
  Check((Image.Width = OriginalWidth * 6) and (Image.Height = OriginalHeight * 6),
    'Maximum zoom output is not rendered to size');
  Track('専用拡大率 (%)')^.Value := 25;
  Render(6);
  Check(Image.Width = OriginalWidth div 4, 'Minimum zoom output is not rendered to size');
  Track('専用拡大率 (%)')^.Value := NaN;
  Render(0);
  Check(Image.Width = OriginalWidth, 'Invalid zoom was not sanitized');
end;

procedure CheckRaceDrawing;
const
  START_COLUMNS: array[1..5] of Integer = (-128, -64, 0, 64, 128);
var
  Count, Column, FiveColumnWidth: Integer;
  Off, AllRed, PitRed, LitNight: string;
  P: TPIXEL_RGBA;

  function IsRed(X, Y: Integer): Boolean;
  var
    Lamp: TPIXEL_RGBA;
  begin
    Lamp := Pixel(X, Y);
    Result := (Lamp.A = 255) and (Lamp.R > 175) and (Lamp.R > Lamp.G + 75);
  end;

begin
  Choice('種類')^.Value := 4;
  Choice('点灯方式')^.Value := 1;
  Track('時間帯')^.Value := 12;
  Track('専用拡大率 (%)')^.Value := 100;
  Off := Snapshot(0);
  FiveColumnWidth := Image.Width;
  Check((Pixel(-94, 0).A = 0) and (Pixel(0, 110).A = 0),
    'Race panels need transparent gaps and background');
  SaveFrame('10-race-start-off');

  for Count := 0 to 5 do
  begin
    Track('赤の点灯列数')^.Value := Count;
    Render(500 - Count);
    Check(Image.Width = FiveColumnWidth, 'Changing the start state changed the image width');
    for Column := Low(START_COLUMNS) to High(START_COLUMNS) do
      Check((IsRed(START_COLUMNS[Column], 25) = (Column <= Count)) and
        (IsRed(START_COLUMNS[Column], 75) = (Column <= Count)) and
        not IsRed(START_COLUMNS[Column], -75) and not IsRed(START_COLUMNS[Column], -25),
        Format('Unexpected start lights: %d red columns, column %d', [Count, Column]));
    if Count = 3 then
      SaveFrame('11-race-start-three-red');
  end;
  SaveFrame('12-race-start-all-red');
  AllRed := Snapshot(0.125);
  Track('赤の点灯列数')^.Value := 0;
  Check(Snapshot(0.125) = Off, 'Race start must clear every red light at the same time');
  Track('赤の点灯列数')^.Value := 5;
  Track('時間オフセット')^.Value := 9;
  Choice('初期信号状態')^.Value := 2;
  Check((Snapshot(720) = AllRed) and (Snapshot(0) = AllRed),
    'Road sequence or elapsed time affected the race lights');
  Track('赤の点灯列数')^.Value := NaN;
  Check(Snapshot(0) = Off, 'Invalid number of red columns should turn red off');

  Track('赤の点灯列数')^.Value := 5;
  Track('橙点灯')^.Value := 1;
  Render(0);
  P := Pixel(128, -75);
  Check((P.R > 180) and (P.G > 120) and (P.G > P.B + 50) and IsRed(128, 75),
    'Amber must be available independently of the red countdown');
  SaveFrame('13-race-start-amber-red');
  Track('橙点灯')^.Value := 0;
  Check(Snapshot(0) = AllRed, 'Amber left a glow after turning off');

  Track('赤の点灯列数')^.Value := 0;
  Track('緑点灯')^.Value := 1;
  Toggle('ピット出口灯を表示')^.Value := 1;
  Track('ピット出口の状態')^.Value := 1;
  PitRed := Snapshot(0);
  P := Pixel(-128, -25);
  Check((P.G > 175) and (P.G > P.R + 70) and not IsRed(-128, 75),
    'Formation green must illuminate the second row');
  Check((Image.Width > FiveColumnWidth) and IsRed(216, -25) and IsRed(216, 25) and
    not IsRed(216, 75), 'Pit red pair is missing or out of position');
  SaveFrame('14-race-start-green-pit-red');

  Track('ピット出口の状態')^.Value := 2;
  Track('ピット出口の青点灯')^.Value := 1;
  Render(0);
  P := Pixel(216, 75);
  Check((P.G > 175) and (P.G > P.R + 70) and not IsRed(216, 25),
    'Pit green must replace the pit red pair');
  for Count := -1 to 1 do
  begin
    P := Pixel(280, 25 + Count * 50);
    Check((P.B > 175) and (P.B > P.R + 70), 'Pit blue stack is incomplete');
  end;
  SaveFrame('15-race-start-green-pit-blue');
  Track('ピット出口の状態')^.Value := 1;
  Track('ピット出口の青点灯')^.Value := 0;
  Check(Snapshot(0) = PitRed, 'Pit lights left a glow after reverting the state');

  Toggle('ピット出口灯を表示')^.Value := 0;
  Track('緑点灯')^.Value := 0;
  Track('スタート灯の列数')^.Value := 3;
  Track('赤の点灯列数')^.Value := 5;
  Render(0);
  Check((Image.Width < FiveColumnWidth) and IsRed(-64, 75) and IsRed(0, 75) and
    IsRed(64, 75), 'Three-column layout must fit three red pairs around the origin');
  Track('赤の点灯列数')^.Value := 1.49;
  Render(2);
  Check(IsRed(-64, 75) and not IsRed(0, 75), 'Red count should round to the nearest column');
  Track('赤の点灯列数')^.Value := 1.5;
  Render(1);
  Check(IsRed(0, 75) and not IsRed(64, 75), 'Red count should round up at a half column');

  Track('スタート灯の列数')^.Value := 0;
  Render(0);
  Check(IsRed(0, 75) and (Image.Width < 100), 'Race layout must have at least one column');
  Track('スタート灯の列数')^.Value := NaN;
  Track('赤の点灯列数')^.Value := 5;
  Track('時間帯')^.Value := 0;
  LitNight := Snapshot(0);
  Track('赤の点灯列数')^.Value := 1;
  Render(9);
  Track('赤の点灯列数')^.Value := 0;
  Render(3);
  Track('赤の点灯列数')^.Value := 5;
  Check(Snapshot(0) = LitNight, 'Night glow changed after seeking back to an earlier light state');
  Video.UserData := SecondSession;
  Check(Snapshot(0) = LitNight, 'Race state depends on another instance or its old housing');
  Video.UserData := FirstSession;
  SaveFrame('16-race-start-red-night');

  Toggle('ピット出口灯を表示')^.Value := 1;
  Track('専用拡大率 (%)')^.Value := 600;
  Render(0);
  Check((Image.Width = 3900) and (Image.Height = 1440), 'Race lights maximum zoom size is incorrect');
end;

procedure Run;
var
  Module: HMODULE;
  Initialize: TInitialize;
  Required: TRequired;
  Uninitialize: TUninitialize;
  GetTable: TGetTable;
begin
  Check(ParamCount = 2, 'Usage: SignalLight_Auf2Tests <AUF2 path> <PNG directory>');
  ImageDirectory := IncludeTrailingPathDelimiter(ExpandFileName(ParamStr(2)));
  ForceDirectories(ImageDirectory);
  Module := LoadLibrary(PChar(ExpandFileName(ParamStr(1))));
  Check(Module <> 0, 'AUF2 failed to load');
  try
    Initialize := TInitialize(GetProcAddress(Module, 'InitializePlugin'));
    Required := TRequired(GetProcAddress(Module, 'RequiredVersion'));
    Uninitialize := TUninitialize(GetProcAddress(Module, 'UninitializePlugin'));
    GetTable := TGetTable(GetProcAddress(Module, 'GetFilterPluginTable'));
    Check(Assigned(Initialize) and Assigned(Required) and Assigned(Uninitialize) and
      Assigned(GetTable), 'Missing exports');
    Check(Required() = 2011600, 'Incorrect version requirement');
    Check(Initialize(Required() - 1) = 0, 'Unsupported host accepted');
    Check(Initialize(Required()) = 1, 'Initialization failed');
    try
      Plugin := GetTable();
      CheckRegistration;
      FirstSession := Plugin^.Func_Create(1);
      SecondSession := Plugin^.Func_Create(2);
      try
        Check((FirstSession <> nil) and (SecondSession <> nil) and
          (FirstSession <> SecondSession), 'Session creation failed');
        Video.Object_ := @Obj;
        Video.Param := @Param;
        Video.GetImageData := GetImageData;
        Video.SetImageData := Capture;
        Video.UserData := FirstSession;
        Param.X := 120;
        Param.RZ := 12;
        Param.Alpha := 0.63;
        CheckSequenceAndDrawing;
        CheckRaceDrawing;
      finally
        Plugin^.Func_Destroy(2, SecondSession);
        Plugin^.Func_Destroy(1, FirstSession);
      end;
    finally
      Uninitialize;
    end;
  finally
    FreeLibrary(Module);
  end;
  Writeln('PASS: AUF2 registration, road sequencing, race states, zoom and per-instance caches');
end;

begin
  try
    Run;
  except
    on E: Exception do
    begin
      Writeln(ErrOutput, 'FAIL: ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
