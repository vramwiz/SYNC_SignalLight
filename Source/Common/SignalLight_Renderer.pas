unit SignalLight_Renderer;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only

// エフェクト単位で完成画像を再利用し、灯火と目盛りは部分領域だけ更新する。

interface

uses AviUtl2FilterTypes, SignalLight_Settings, SignalLight_Raster, SignalLight_Artwork;

type
  TSignalRenderer = class
  private
    FCanvas: TSignalCanvas;
    FAppearance: TSignalAppearance;
    FLayout: TSignalLayout;
    FLight: TSignalLightLevel;
    // 灯火の下には筐体、目盛りの下には現在の灯火を含む画像を退避する。
    FLampPatch: TSignalPatch;
    FWaitPatches: array[TSignalWaitColumn] of TSignalPatch;
    FLastLamp: TSignalLamp;
    FLastRaceLamps: TRaceLampSet;
    FLastBars: Integer;
    FLastWaitOnTop: Boolean;
    FLastTint: Cardinal;
    FValid: Boolean;
    procedure Rebuild(const A: TSignalAppearance);
    procedure RenderRoad(const A: TSignalAppearance; const Frame: TSignalFrame;
      Tint: Cardinal; RebuildHousing: Boolean);
    procedure RenderRace(const A: TSignalAppearance; const State: TRaceSignalState;
      Tint: Cardinal; RebuildHousing: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    // 現在の設定を反映し、描画器所有のRGBAとサイズを返す。
    // 画素ポインターは次のRenderまたは破棄まで有効。借用中の並行呼び出しは呼出側で防ぐ。
    procedure Render(const A: TSignalAppearance; const Frame: TSignalFrame;
      Tint: Cardinal; out Pixels: PPIXEL_RGBA; out Width, Height: Integer);
  end;

implementation

uses System.Types;

constructor TSignalRenderer.Create;
begin
  inherited Create;
  FCanvas := TSignalCanvas.Create;
end;

destructor TSignalRenderer.Destroy;
begin
  FCanvas.Free;
  inherited;
end;

procedure TSignalRenderer.Rebuild(const A: TSignalAppearance);
var
  Column: TSignalWaitColumn;
begin
  FAppearance := A;
  FLayout := MakeLayout(A);
  FLight := SampleLight(A.Hour);
  FCanvas.Reset(FLayout.HalfWidth, FLayout.HalfHeight, A.Zoom / 100);
  DrawHousing(FCanvas, A, FLayout, FLight);
  FLastLamp := slNone;
  FLastRaceLamps := [];
  FLastBars := SIGNAL_WAIT_HIDDEN;
  FLampPatch := Default(TSignalPatch);
  for Column := Low(TSignalWaitColumn) to High(TSignalWaitColumn) do
    FWaitPatches[Column] := Default(TSignalPatch);
end;

procedure TSignalRenderer.RenderRoad(const A: TSignalAppearance; const Frame: TSignalFrame;
  Tint: Cardinal; RebuildHousing: Boolean);
var
  UpdateLamp, ShowWait, UpdateWait, RefreshWaitPatch: Boolean;
  WaitY: Double;
  Column: TSignalWaitColumn;
  P: TPointF;
begin
  UpdateLamp := RebuildHousing or (Frame.Lamp <> FLastLamp) or
    ((Frame.Lamp <> slNone) and (Tint <> FLastTint));
  ShowWait := Frame.WaitBars <> SIGNAL_WAIT_HIDDEN;
  RefreshWaitPatch := UpdateLamp or (Frame.WaitOnTop <> FLastWaitOnTop) or
    (FLastBars = SIGNAL_WAIT_HIDDEN);
  UpdateWait := (ShowWait and RefreshWaitPatch) or (Frame.WaitBars <> FLastBars);

  if UpdateLamp or UpdateWait then
  begin
    // 描画途中で例外が起きた場合は、次の呼び出しで筐体から再描画する。
    FValid := False;
    if RebuildHousing then
      Rebuild(A)
    else if UpdateWait and (FLastBars <> SIGNAL_WAIT_HIDDEN) then
      // グローと目盛りが重なるため、上に合成した目盛りから先に戻す。
      for Column := Low(TSignalWaitColumn) to High(TSignalWaitColumn) do
        FCanvas.RestorePatch(FWaitPatches[Column]);

    if UpdateLamp then
    begin
      // 2灯のグロー範囲が重なる場合も、先に前の灯火の領域を戻す。
      if FLastLamp <> slNone then
        FCanvas.RestorePatch(FLampPatch);
      if Frame.Lamp <> slNone then
      begin
        if Frame.Lamp <> FLastLamp then
        begin
          P := FLayout.Lamps[Frame.Lamp];
          FCanvas.SavePatch(FLampPatch, FCanvas.PixelBounds(
            P.X - LAMP_PATCH_RADIUS, P.Y - LAMP_PATCH_RADIUS,
            P.X + LAMP_PATCH_RADIUS, P.Y + LAMP_PATCH_RADIUS));
        end;
        DrawLitLamp(FCanvas, A, FLayout, FLight, Frame.Lamp, Tint);
      end;
      FLastLamp := Frame.Lamp;
      FLastTint := Tint;
    end;

    if UpdateWait and ShowWait then
    begin
      if Frame.WaitOnTop then
        WaitY := FLayout.Lamps[slRed].Y
      else
        WaitY := FLayout.Lamps[slGreen].Y;
      for Column := Low(TSignalWaitColumn) to High(TSignalWaitColumn) do
      begin
        if RefreshWaitPatch then
          FCanvas.SavePatch(FWaitPatches[Column], WaitColumnArea(FCanvas, WaitY, Column));
        DrawWaitColumn(FCanvas, WaitY, FLight, Column, Frame.WaitOnTop, Frame.WaitBars);
      end;
    end;
    FLastWaitOnTop := Frame.WaitOnTop;
    FLastBars := Frame.WaitBars;
    FValid := True;
  end;
end;

procedure TSignalRenderer.RenderRace(const A: TSignalAppearance; const State: TRaceSignalState;
  Tint: Cardinal; RebuildHousing: Boolean);
var
  Lit: TRaceLampSet;
begin
  if RebuildHousing then
  begin
    FValid := False;
    Rebuild(A);
  end;

  Lit := RaceLitLamps(FLayout, State);
  if (Lit <> FLastRaceLamps) or ((Lit <> []) and (Tint <> FLastTint)) then
  begin
    FValid := False;
    // 複数のグローが重なるため、全灯火を同じ消灯画像の上に描き直す。
    if FLastRaceLamps <> [] then
      FCanvas.RestorePatch(FLampPatch);
    if Lit <> [] then
    begin
      if Length(FLampPatch.Pixels) = 0 then
        FCanvas.SavePatch(FLampPatch, Rect(0, 0, FCanvas.Width, FCanvas.Height));
      DrawRaceLights(FCanvas, A, FLayout, FLight, Lit, Tint);
    end;
    FLastRaceLamps := Lit;
    FLastTint := Tint;
  end;
  FValid := True;
end;

procedure TSignalRenderer.Render(const A: TSignalAppearance; const Frame: TSignalFrame;
  Tint: Cardinal; out Pixels: PPIXEL_RGBA; out Width, Height: Integer);
var
  RebuildHousing: Boolean;
begin
  RebuildHousing := not FValid or not A.SameAs(FAppearance);
  if A.Kind = skRaceStart then
    RenderRace(A, Frame.Race, Tint, RebuildHousing)
  else
    RenderRoad(A, Frame, Tint, RebuildHousing);

  Width := FCanvas.Width;
  Height := FCanvas.Height;
  Pixels := FCanvas.PixelData;
end;

end.
