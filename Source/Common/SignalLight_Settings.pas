unit SignalLight_Settings;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only

// 設定値と純粋な時刻評価。再生順序やレンダラーの状態には依存しない。

interface

const
  SIGNAL_MIN_ZOOM = 25;
  SIGNAL_MAX_ZOOM = 600;
  SIGNAL_MAX_POLE = 350;
  SIGNAL_MAX_DURATION = 600;
  SIGNAL_MAX_OFFSET = 10;
  SIGNAL_WAIT_BARS = 10;
  SIGNAL_WAIT_HIDDEN = -1;
  SIGNAL_RACE_MAX_COLUMNS = 5;

type
  TSignalKind = (skHorizontal, skVertical, skPedestrian, skPedestrianWait, skRaceStart);
  TSignalOptics = (soBulb, soLED);
  TSignalPhase = (spRed, spGreen, spYellow, spGreenBlink);
  TSignalLamp = (slNone, slRed, slGreen, slYellow, slRaceGreen, slRaceBlue);
  TRacePitExit = (rpeOff, rpeRed, rpeGreen);

  TRaceSignalState = record
    RedColumns: Integer;
    Amber, Green, PitBlue: Boolean;
    PitExit: TRacePitExit;
  end;

  TSignalAppearance = record
    Kind: TSignalKind;
    Optics: TSignalOptics;
    Zoom, Hour, PoleLength: Double; // %, 24時間表記, 100%時の画素
    BodyColor, PoleColor, HoodColor: Cardinal; // $RRGGBB
    ShowHood: Boolean;
    RaceColumns: Integer;
    ShowPitExit: Boolean;
    // 筐体とレンズのキャッシュを再利用できる設定かどうかを比較する。
    function SameAs(const Other: TSignalAppearance): Boolean;
  end;

  TSignalTiming = record
    StartPhase: TSignalPhase;
    Duration: array[TSignalPhase] of Double;
    Offset, BlinkPeriod: Double; // 秒
    RepeatCycle: Boolean;
  end;

  TSignalFrame = record
    Lamp: TSignalLamp;
    WaitBars: Integer; // SIGNAL_WAIT_HIDDEN のときは目盛り自体を描かない。
    WaitOnTop: Boolean;
    Race: TRaceSignalState;
  end;

// 非有限な値を既定値に戻してからホスト項目の範囲に収める。
function BoundedValue(Value, LowValue, HighValue, DefaultValue: Double): Double;

// 歩行者用の2種類は同じシーケンスと人物マークを使う。
function IsPedestrian(Kind: TSignalKind): Boolean;

// 配置開始からの経過秒と設定だけで灯火を返す。歩行者信号2では目盛りの段数と位置も返す。
function EvaluateSignal(Kind: TSignalKind; const Timing: TSignalTiming;
  Elapsed: Double): TSignalFrame;

implementation

uses System.Math;

type
  TPhaseOrder = array[0..2] of TSignalPhase;

const
  // 十進の設定値の加減算による誤差を切替境界で吸収する。
  TIME_EPSILON = 1E-9;
  VEHICLE_PHASES: TPhaseOrder = (spRed, spGreen, spYellow);
  PEDESTRIAN_PHASES: TPhaseOrder = (spRed, spGreen, spGreenBlink);
  PHASE_LAMP: array[TSignalPhase] of TSignalLamp = (slRed, slGreen, slYellow, slGreen);

function TSignalAppearance.SameAs(const Other: TSignalAppearance): Boolean;
begin
  Result := (Kind = Other.Kind) and (Optics = Other.Optics) and
    (Zoom = Other.Zoom) and (Hour = Other.Hour) and (PoleLength = Other.PoleLength) and
    (BodyColor = Other.BodyColor) and (PoleColor = Other.PoleColor) and
    (HoodColor = Other.HoodColor) and (ShowHood = Other.ShowHood) and
    (RaceColumns = Other.RaceColumns) and (ShowPitExit = Other.ShowPitExit);
end;

function BoundedValue(Value, LowValue, HighValue, DefaultValue: Double): Double;
begin
  if IsNaN(Value) or IsInfinite(Value) then
    Exit(DefaultValue);
  Result := EnsureRange(Value, LowValue, HighValue);
end;

function IsPedestrian(Kind: TSignalKind): Boolean;
begin
  Result := Kind in [skPedestrian, skPedestrianWait];
end;

function CyclePosition(Time, Period: Double): Double;
begin
  Result := Time - Int(Time / Period) * Period;
  if Result < 0 then
    Result := Result + Period;
  if (Result < TIME_EPSILON) or (Period - Result < TIME_EPSILON) then
    Result := 0;
end;

function EvaluateSignal(Kind: TSignalKind; const Timing: TSignalTiming;
  Elapsed: Double): TSignalFrame;
var
  Phases: TPhaseOrder;
  StartPhase, Phase: TSignalPhase;
  StartIndex, I: Integer;
  Position, Cycle, Duration, BlinkPeriod, BlinkPause: Double;
begin
  Result := Default(TSignalFrame);
  StartPhase := Timing.StartPhase;
  BlinkPause := 0;
  if IsPedestrian(Kind) then
  begin
    Phases := PEDESTRIAN_PHASES;
    if StartPhase = spYellow then
      StartPhase := spGreenBlink;
    // 青点灯に続く最初の点滅を区別できるよう、手前に消灯を挟む。
    if (Timing.Duration[spGreen] > 0) and (Timing.Duration[spGreenBlink] > 0) and
      (Timing.RepeatCycle or (StartPhase <> spGreenBlink)) then
      BlinkPause := Timing.BlinkPeriod * 0.5;
  end
  else
  begin
    Phases := VEHICLE_PHASES;
    if StartPhase = spGreenBlink then
      StartPhase := spGreen;
  end;

  // 周期の終了時と全区間が0秒のときは、設定された開始色で静止する。
  Result.Lamp := PHASE_LAMP[StartPhase];
  Result.WaitBars := SIGNAL_WAIT_HIDDEN;
  Result.WaitOnTop := StartPhase in [spGreen, spGreenBlink];
  if Kind = skPedestrianWait then
    Result.WaitBars := 0;
  Cycle := BlinkPause;
  StartIndex := 0;
  for I := Low(Phases) to High(Phases) do
  begin
    Cycle := Cycle + Timing.Duration[Phases[I]];
    if Phases[I] = StartPhase then
      StartIndex := I;
  end;
  if Cycle <= TIME_EPSILON then
    Exit;

  if IsNaN(Elapsed) or IsInfinite(Elapsed) then
    Elapsed := 0;
  // 繰り返しでは負のオフセットも周期内へ折り返す。一周で止める場合は開始前を0秒として扱う。
  Position := Elapsed + Timing.Offset;
  if Timing.RepeatCycle then
    Position := CyclePosition(Position, Cycle)
  else
  begin
    Position := Max(0.0, Position);
    if Position + TIME_EPSILON >= Cycle then
      Exit;
  end;

  for I := Low(Phases) to High(Phases) do
  begin
    Phase := Phases[(StartIndex + I) mod Length(Phases)];
    Duration := Timing.Duration[Phase];
    if (Duration > 0) and (Position + TIME_EPSILON < Duration) then
    begin
      Result.Lamp := PHASE_LAMP[Phase];
      if Phase = spGreenBlink then
      begin
        Result.WaitBars := SIGNAL_WAIT_HIDDEN;
        BlinkPeriod := Timing.BlinkPeriod;
        if CyclePosition(Position, BlinkPeriod) + TIME_EPSILON >= BlinkPeriod * 0.5 then
          Result.Lamp := slNone;
      end
      else if Kind = skPedestrianWait then
      begin
        Result.WaitOnTop := Phase = spGreen;
        // 全点灯から全消灯までの各段数に、同じ長さの表示時間を割り当てる。
        Result.WaitBars := Max(0, SIGNAL_WAIT_BARS -
          Floor(Position / Duration * (SIGNAL_WAIT_BARS + 1) + TIME_EPSILON));
      end;
      Exit;
    end;
    if (Phase = spGreen) and (BlinkPause > 0) then
    begin
      Duration := Duration + BlinkPause;
      if Position + TIME_EPSILON < Duration then
      begin
        Result.Lamp := slNone;
        Result.WaitBars := SIGNAL_WAIT_HIDDEN;
        Exit;
      end;
    end;
    Position := Max(0.0, Position - Duration);
  end;
end;

end.
