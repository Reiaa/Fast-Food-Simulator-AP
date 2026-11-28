# FastFoodSimulatorAP

This folder combines the Archipelago Lua gameplay mod and its native C++ bridge.

## Install

1. Copy this `FastFoodSimulatorAP` folder into `ue4ss/Mods/`.
2. In `ue4ss/Mods/mods.txt`, keep one enabled entry:

   `FastFoodSimulatorAP : 1`

3. Remove the old separate `FastFoodSimulatorAPNative` / `NativeAP` folder from `ue4ss/Mods/` and remove its old `FastFoodSimulatorAPNative : 1` entry from `mods.txt`. Do not leave both native DLL copies enabled.

UE4SS loads the C++ bridge from `dlls/main.dll` and the Lua mod from `scripts/main.lua` in this same folder. It starts the C++ bridge before Lua scripts.

