unit SignalLight_Parameters;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only

// AviUtl2のパラメータ登録と、コールバック中の設定値の読み取り。

interface

uses SignalLight_Settings;

// 設定項目の実体はDLLが保持する。テーブル初期化後に一度呼ぶ。
procedure RegisterSignalParameters;
// 描画設定、選択した種類の点灯設定、$RRGGBBの色補正を返す。
// 項目の現在値は変更しない。
procedure ReadSignalSettings(out Appearance: TSignalAppearance;
  out Timing: TSignalTiming; out Race: TRaceSignalState; out LampTint: Cardinal);

implementation

uses AviUtl2FilterTypes, PluginFilterTable;

type
  TSteadyPhase = spRed..spYellow;

const
  DEFAULT_START_PHASE = spGreen;
  // SDKのFILTER_ITEM_HIDE_RULE::OPERATORと同じ値。
  HIDE_EQUAL = 0;
  HIDE_NOT_EQUAL = 1;
  MIN_BLINK_SPEED = 0.01;
  MAX_BLINK_SPEED = 50;
  DEFAULT_BLINK_SPEED = 0.50;
  MAX_BLINK_COUNT = 600;
  DEFAULT_BLINK_COUNT = 3;
  DEFAULT_DURATIONS: array[TSteadyPhase] of Double = (3, 3, 1);
  DURATION_NAMES: array[TSteadyPhase] of PWideChar = ('赤点灯時間', '青点灯時間', '黄点灯時間');

  // 既存の選択肢との対応を保つため、表示名を変えるときも並びと値を維持する。
  KINDS: array[0..5] of TFILTER_ITEM_SELECT_ITEM = (
    (Name: '車両用横型'; Value: Ord(skHorizontal)),
    (Name: '車両用縦型'; Value: Ord(skVertical)),
    (Name: '歩行者信号1'; Value: Ord(skPedestrian)),
    (Name: '歩行者信号2'; Value: Ord(skPedestrianWait)),
    (Name: 'レース用'; Value: Ord(skRaceStart)),
    (Name: nil; Value: 0));
  OPTICS: array[0..2] of TFILTER_ITEM_SELECT_ITEM = (
    (Name: '電球式'; Value: Ord(soBulb)),
    (Name: 'LED式'; Value: Ord(soLED)),
    (Name: nil; Value: 0));
  START_PHASES: array[0..3] of TFILTER_ITEM_SELECT_ITEM = (
    (Name: '赤'; Value: Ord(spRed)),
    (Name: '青'; Value: Ord(spGreen)),
    (Name: '黄色'; Value: Ord(spYellow)),
    (Name: nil; Value: 0));

var
  SignalKind, OpticsKind, StartPhase: TFILTER_ITEM_SELECT;
  Zoom, Hour, PoleLength, Offset, BlinkSpeed, BlinkCount: TFILTER_ITEM_TRACK;
  Durations: array[TSteadyPhase] of TFILTER_ITEM_TRACK;
  BodyColor, PoleColor, HoodColor, LampTintItem: TFILTER_ITEM_COLOR;
  ShowHood, ShowPole, RepeatCycle: TFILTER_ITEM_CHECK;
  AppearanceGroup, AccessoriesGroup, SequenceGroup, RaceGroup: TFILTER_ITEM_GROUP;
  RaceColumns, RaceRed, RaceAmber, RaceGreen, RacePitSignal, RacePitBlue: TFILTER_ITEM_TRACK;
  ShowRacePit: TFILTER_ITEM_CHECK;
  HideRules: array[0..18] of TFILTER_ITEM_HIDE_RULE;

procedure RegisterSignalParameters;
var
  Phase: TSteadyPhase;
  RuleIndex: Integer;

  procedure HideForKind(ConditionOperator: Integer; const Items: array of PWideChar);
  var
    ItemName: PWideChar;
  begin
    for ItemName in Items do
    begin
      AddHideRule(HideRules[RuleIndex], ItemName, SignalKind.Name,
        ConditionOperator, Ord(skRaceStart));
      Inc(RuleIndex);
    end;
  end;

begin
  AddSelect(SignalKind, '種類', Ord(skHorizontal), @KINDS[0]);
  AddSelect(OpticsKind, '点灯方式', Ord(soBulb), @OPTICS[0]);
  AddTrack(Zoom, '専用拡大率 (%)', 100, SIGNAL_MIN_ZOOM, SIGNAL_MAX_ZOOM, 1);
  AddTrack(Hour, '時間帯', 12, 0, 24, 0.01);

  AddGroup(AppearanceGroup, '外観', 0);
  AddColor(BodyColor, '本体色', $7C, $80, $7E);
  AddColor(PoleColor, '支柱色', $88, $8A, $85);
  AddColor(HoodColor, 'フード色', $29, $2B, $26);
  AddColor(LampTintItem, '点灯色の補正', $FF, $FF, $FF);
  AddTrack(PoleLength, '支柱の長さ', 176, 0, SIGNAL_MAX_POLE, 1);

  AddGroup(AccessoriesGroup, '付属物', 0);
  AddCheck(ShowHood, '遮光フード', 1);
  AddCheck(ShowPole, '支柱', 1);

  AddGroup(SequenceGroup, 'シーケンス', 0);
  AddSelect(StartPhase, '初期信号状態', Ord(DEFAULT_START_PHASE), @START_PHASES[0]);
  AddTrack(Offset, '時間オフセット', 0, 0, SIGNAL_MAX_OFFSET, 0.01);
  for Phase := Low(TSteadyPhase) to High(TSteadyPhase) do
    AddTrack(Durations[Phase], DURATION_NAMES[Phase], DEFAULT_DURATIONS[Phase], 0, SIGNAL_MAX_DURATION, 0.01);
  AddTrack(BlinkSpeed, '点滅速度', DEFAULT_BLINK_SPEED, 0, MAX_BLINK_SPEED, 0.01);
  AddTrack(BlinkCount, '点滅回数', DEFAULT_BLINK_COUNT, 0, MAX_BLINK_COUNT, 1);
  AddCheck(RepeatCycle, 'シーケンス繰り返し', 1);

  AddGroup(RaceGroup, 'レース用設定', 1);
  AddTrack(RaceColumns, 'スタート灯の列数', SIGNAL_RACE_MAX_COLUMNS, 1, SIGNAL_RACE_MAX_COLUMNS, 1);
  AddTrack(RaceRed, '赤の点灯列数', 0, 0, SIGNAL_RACE_MAX_COLUMNS, 1);
  AddTrack(RaceAmber, '橙点灯', 0, 0, 1, 1);
  AddTrack(RaceGreen, '緑点灯', 0, 0, 1, 1);
  AddCheck(ShowRacePit, 'ピット出口灯を表示', 0);
  AddTrack(RacePitSignal, 'ピット出口の状態', 0, Ord(Low(TRacePitExit)), Ord(High(TRacePitExit)), 1);
  AddTrack(RacePitBlue, 'ピット出口の青点灯', 0, 0, 1, 1);

  RuleIndex := 0;
  HideForKind(HIDE_NOT_EQUAL, [RaceGroup.Name, RaceColumns.Name, RaceRed.Name,
    RaceAmber.Name, RaceGreen.Name, ShowRacePit.Name, RacePitSignal.Name, RacePitBlue.Name]);
  HideForKind(HIDE_EQUAL, [PoleLength.Name, ShowPole.Name, SequenceGroup.Name,
    StartPhase.Name, Offset.Name, BlinkSpeed.Name, BlinkCount.Name, RepeatCycle.Name]);
  for Phase := Low(TSteadyPhase) to High(TSteadyPhase) do
    HideForKind(HIDE_EQUAL, [Durations[Phase].Name]);
end;

function ColorCode(const Item: TFILTER_ITEM_COLOR): Cardinal;
begin
  Result := (Cardinal(Item.R) shl 16) or (Cardinal(Item.G) shl 8) or Item.B;
end;

function ReadTrack(const Item: TFILTER_ITEM_TRACK; DefaultValue: Double): Double;
begin
  Result := BoundedValue(Item.Value, Item.S, Item.E, DefaultValue);
end;

function ReadIntegerTrack(const Item: TFILTER_ITEM_TRACK; DefaultValue: Integer): Integer;
begin
  Result := Trunc(ReadTrack(Item, DefaultValue) + 0.5);
end;

procedure ReadSignalSettings(out Appearance: TSignalAppearance;
  out Timing: TSignalTiming; out Race: TRaceSignalState; out LampTint: Cardinal);
var
  Phase: TSteadyPhase;
  Speed: Double;
  Count: Integer;
begin
  Appearance := Default(TSignalAppearance);
  Timing := Default(TSignalTiming);
  Race := Default(TRaceSignalState);
  if (SignalKind.Value >= Ord(Low(TSignalKind))) and
    (SignalKind.Value <= Ord(High(TSignalKind))) then
    Appearance.Kind := TSignalKind(SignalKind.Value);
  Appearance.Optics := soBulb;
  if OpticsKind.Value = Ord(soLED) then
    Appearance.Optics := soLED;
  Appearance.Zoom := BoundedValue(Zoom.Value, SIGNAL_MIN_ZOOM, SIGNAL_MAX_ZOOM, 100);
  Appearance.Hour := BoundedValue(Hour.Value, 0, 24, 12);
  if Appearance.Hour = 24 then
    Appearance.Hour := 0;
  Appearance.BodyColor := ColorCode(BodyColor);
  Appearance.PoleColor := ColorCode(PoleColor);
  Appearance.HoodColor := ColorCode(HoodColor);
  Appearance.ShowHood := ShowHood.Value <> 0;
  LampTint := ColorCode(LampTintItem);

  if Appearance.Kind = skRaceStart then
  begin
    Appearance.RaceColumns := ReadIntegerTrack(RaceColumns, SIGNAL_RACE_MAX_COLUMNS);
    Appearance.ShowPitExit := ShowRacePit.Value <> 0;
    Race.RedColumns := ReadIntegerTrack(RaceRed, 0);
    Race.Amber := ReadIntegerTrack(RaceAmber, 0) <> 0;
    Race.Green := ReadIntegerTrack(RaceGreen, 0) <> 0;
    if Appearance.ShowPitExit then
    begin
      Race.PitExit := TRacePitExit(ReadIntegerTrack(RacePitSignal, Ord(rpeOff)));
      Race.PitBlue := ReadIntegerTrack(RacePitBlue, 0) <> 0;
    end;
    Exit;
  end;

  if ShowPole.Value <> 0 then
    Appearance.PoleLength := BoundedValue(PoleLength.Value, 0, SIGNAL_MAX_POLE, 176);
  Timing.StartPhase := DEFAULT_START_PHASE;
  if (StartPhase.Value >= Ord(Low(TSignalPhase))) and
    (StartPhase.Value <= Ord(High(TSignalPhase))) then
    Timing.StartPhase := TSignalPhase(StartPhase.Value);
  for Phase := Low(TSteadyPhase) to High(TSteadyPhase) do
    Timing.Duration[Phase] := ReadTrack(Durations[Phase], DEFAULT_DURATIONS[Phase]);
  Timing.Offset := ReadTrack(Offset, 0);
  Timing.RepeatCycle := RepeatCycle.Value <> 0;

  Speed := ReadTrack(BlinkSpeed, DEFAULT_BLINK_SPEED);
  // 旧版の自動指定で保存された 0 も、標準の点灯・消灯時間として扱う。
  if Speed = 0 then
    Speed := DEFAULT_BLINK_SPEED;
  Count := ReadIntegerTrack(BlinkCount, DEFAULT_BLINK_COUNT);
  Timing.BlinkPeriod := 2 * BoundedValue(Speed, MIN_BLINK_SPEED, MAX_BLINK_SPEED, DEFAULT_BLINK_SPEED);
  Timing.Duration[spGreenBlink] := Count * Timing.BlinkPeriod;
end;

end.
