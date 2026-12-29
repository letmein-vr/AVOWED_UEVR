# Avowed – UEVR VR Profile

A full motion-controller VR conversion of Avowed for UEVR. It has visible hands or full IK arms with your own body and legs, weapons and shields held in your hands, and two melee styles: swing to attack, or physical melee where your weapon has to actually hit. You draw the bow by hand and throw grenades with a real swing. It also adds shield blocking by raising your shield, the ability wheel at your left hand, a shoulder gesture for the inventory, and roomscale movement.

This profile is built on **jbusfield's original Avowed UEVR mod**, [jbusfield/AV_UEVR](https://github.com/jbusfield/AV_UEVR), and his uevrlib framework. Special thanks to praydog, jbusfield, markmon and joeyhodge!

![Avowed VR](screenshots/avowedvr.png)

## IMPORTANT!

- **Easiest:** download `AvowedVR_Launcher.exe` from the [latest release](https://github.com/letmein-vr/AVOWED_UEVR/releases/latest). It installs the profile and the matching UEVR build, starts the game and injects VR for you (see [Installation](#installation)).
- My custom UEVR build is required. The launcher includes it, and it is attached to every [release](https://github.com/letmein-vr/AVOWED_UEVR/releases) as `UEVR.zip`, next to the profile (`Avowed-Win64-Shipping.zip`).
- **Use the UEVR build from the latest release.** The profile runs in plain Native Stereo with Native Stereo Fix off; with a build from before release 1.1, the right eye is mostly black. Release 1.3.1 comes with a newer build that also looks better in Alternate Frame Warp.
- The profile ships with its plugins (`plugins/`). Keep `luakey.dll`: the inventory gesture uses it.

## Features

### Hands and arms

- **Two hand modes.** Pick **Hands** (VR hands made from your character's own gloves and sleeves) or **IK Arms** (full arms from your shoulders to the controllers, elbows solved in between). Switch live under **Options → Hands Mode** in the Avowed Config panel.
- **Your outfit, your hands.** The hands and arms are copies of what your character is wearing. Changing gloves or chest armour rebuilds them automatically.
- **Your body and legs (IK Arms).** Look down and see your character's own outfit, chest, hips and legs. The legs follow the game's animation, while the chest stays upright under your head. Off by default: switch on **Show My Body And Legs** under **Options**. **Body Forward / Back** and **Chest Height** fit it to you.
- **Hand poses.** Fingers follow your trigger and grip, with grip poses for each weapon type.
- **Weapons locked to your hands.** In both modes, weapons and shields sit firmly in the hand. With IK arms they ride the IK hand with no lag.
- **Hidden when they should be.** Hands and arms hide while swimming, climbing ladders and during scripted animations.

### Weapons and combat

- **Weapons in hand.** Swords, spears, daggers, maces, wands, pistols, grimoires and shields sit in your hands with tuned offsets for each weapon. Bows are held in the left hand. Spell and grimoire effects come from the casting hand.
- **Aim follows your hand.** Attacks aim from the right hand by default, and from the left hand for bows and left-hand actions.
- **Weapon reticule.** A 3D crosshair, pure white, with a brightness slider (1–100).
- **Two melee modes**, switchable live under **Melee → Melee Mode**:
  - **Swing** – swing the controller to attack. A fast swing performs the game's strong (charged) attack. Left, right and downward swings attack; upward swings are ignored. Defaults to the classic fast attack speed (×10) with the attack lunge on.
  - **Physical** – the weapon has to touch the target. It hits enemies and breakables (crates, webs, walls), never your companions, and the hit is aimed at the spot your weapon touched, low crates on the floor included. Hand speed decides a normal or strong attack, and you get a haptic pulse on contact. Hit Forgiveness, Strike Delay, re-hit timing, aim hold time and scan range are all adjustable.
- **Per-mode attack speed and lunge.** Each melee mode keeps its own attack speed and its own "Stop Attack Lunges" setting (the dash toward the target on strong attacks).
- **Left-hand swings** attack in both modes.
- **Shield block.** Raise your shield close to your face to block. The shield shrinks while blocking so it doesn't fill your view (distance and size adjustable).
- **No floating holsters.** The game keeps your other loadout's weapons on the character's body; in VR they would float in front of you, so they are hidden in first person.

### Bow and throwables

- **Draw the bow by hand.** The bow is in your left hand. Reach the string with your right hand, hold the right trigger to take it, pull back and let go to shoot. The string and the limbs follow your hand, and a longer pull shoots faster arrows. Ease the string back to cancel. If your stamina runs out while you hold the string, the arrow flies, as in the flat game.
- **See where the arrow lands.** While the bow is out, the reticule marks the landing point, with the drop at the current pull.
- **Faster arrow reload**, adjustable from the game's speed up to twice as fast.
- **Throw by hand.** Hold the right grip to take the throwable in your right hand, swing and let go to throw it. A harder swing throws further. Letting go without a swing uses the game's aimed throw, and B cancels. The game's throwing arc is hidden (can be turned back on).

### Ability wheel

- **The wheel at your left hand.** Hold the left grip to open the game's ability and item wheel at your hand, and let go to close it. Move the hand or push the left stick to highlight, and press A to select or open the next page.
- **Aim with your right hand.** While the wheel is open, companion abilities and attack orders go where your right controller points.

### Gestures

- **Inventory gesture.** Put your left hand on your left shoulder and squeeze the left grip to open the inventory, with a buzz to confirm. It's more reliable than long-pressing the menu button. Zone size and position are adjustable.

### In-game VR tutorial

- **Every VR feature, page by page.** An illustrated tutorial opens when you first get into gameplay. Bring your left controller up to your eyes and pull the left trigger to open or close it at any time; the game pauses while it is open. With a shield in your left hand it takes two quick pulls, because one pull is a block.

### Conversations

- **NPCs look at you.** In conversations, NPCs and companions look at your headset instead of past your shoulder, also when you lean or move.
- **No more cuts to your own character.** The game likes to film your character while you pick an answer. The view now stays on the person you are talking to.
- Both are on by default and can be switched off under **Options**.

### Animations and scripted moments

- **No camera fights.** Doors, levers, containers, ladders and similar animations no longer fight the VR camera.
- **Per-animation rules.** For chosen animations, your weapons go back to the character and return to your hands afterwards, or either hand's weapon is hidden.

### Body, movement and comfort

- **Roomscale.** Your character follows you as you walk around your play space, and the body turns with your head.
- **Full Body Mode (experimental).** Uses the game's third-person body.
- **Ladders** handled in both first-person and full-body mode.
- **Head-locked game UI,** with a clean black background during loading screens.
- **Lumen toggle** for performance.
- **Native Stereo without Native Fix.** Both eyes render correctly with Native Stereo Fix off, so it is no longer needed. The game's item outlines are not drawn in this mode; turn Native Stereo Fix back on in UEVR if you want them.

## Controls

Everything not listed uses the game's normal gamepad layout through UEVR's default controller bindings.

| Action | Input |
|---|---|
| Move | Left stick |
| Turn | Right stick |
| Attack (right hand) | Right trigger, or swing (Swing mode) / hit with the weapon (Physical mode) |
| Attack (left hand) | Left trigger, or swing the left hand |
| Strong attack | Hold the trigger, or a fast swing |
| Block | Raise the shield close to your face |
| Shoot the bow | Right hand on the string + hold right trigger, pull back, let go |
| Throwable | Hold right grip, swing and let go (B cancels) |
| Ability wheel | Hold left grip; move the hand or left stick to highlight, A selects, let go to close |
| Inventory | Left hand on left shoulder + left grip (or long-press the left menu button) |
| VR tutorial (open / close) | Left controller at your eyes, pull the left trigger (twice to open with a shield) |
| Pause menu | Left menu button |

## Installation

### With the Avowed VR Launcher (recommended)

1. Download `AvowedVR_Launcher.exe` from the [latest release](https://github.com/letmein-vr/AVOWED_UEVR/releases/latest) and run it. It carries the profile and the UEVR build it needs.
2. Pick your options: VR runtime, resolution and turning on the VR tab; hands, body and legs, melee, bow, throwables, ability wheel, shield, inventory gesture, conversations, reticule and tutorial on the Gameplay tab.
3. Press **LAUNCH**. The launcher installs or updates the profile, starts the game through Steam and injects UEVR after a short countdown (**Inject now** skips it).

An existing profile is backed up first, and your Avowed Config settings are kept. The launcher checks GitHub for new releases and offers them with one click.

### By hand

1. Download `UEVR.zip` and `Avowed-Win64-Shipping.zip` from the [releases](https://github.com/letmein-vr/AVOWED_UEVR/releases).
2. Extract `UEVR.zip` and use that UEVR to inject.
3. Import the profile in UEVR (or copy the files into `%APPDATA%\UnrealVRMod\Avowed-Win64-Shipping`).
4. Start the game and inject UEVR.

## Tuning

Everything you need day to day is in the **Avowed Config** panel in the UEVR overlay:

- **Input / UI / Reticule** – turning, UI placement, reticule size, distance and brightness.
- **Options** – Full Body Mode, Hands Mode (Hands / IK Arms), body and legs, inventory gesture, conversations.
- **Shield Block** – gesture on/off, block distance, shield size while blocking.
- **Melee** – melee mode, strong-attack threshold, speed ceiling and hold time, attack speed and lunge per mode, and all physical melee settings.
- **Throwables / Bow / Radial Wheel** – turn each one on or off, and tune swing strength, pull length, arrow reload speed, and the wheel's size and place.
- **VR Tutorial** – show it now, show it when gameplay starts, the open gesture, pause while open, page size, show it again.
- **Settings** – Lumen.

The developer panels (Attachments, Montages, IK rig) are hidden for release. To tune weapon offsets, animation rules or the IK rig, turn them back on:

- `attachments.init(false)` → `true` in `scripts/main.lua` (also shows the accessories panel)
- `montage.init(false)` → `true` in `scripts/main.lua`
- `SHOW_IK_DEV_PANEL = false` → `true` in `scripts/avowed/ik_arms.lua`

## Under the hood

Built on jbusfield's Avowed mod and his shared uevrlib Lua framework (`scripts/libs`), running on my UEVR backend. The Avowed-specific logic is in `scripts/main.lua` and in small modules under `scripts/avowed/`:

- `physical_melee.lua` – contact detection, and steering the game's own melee hit at the touched point.
- `ik_arms.lua` – the IK arms mode, and weapon anchors placed on the IK hands right after each solve.
- `ik_body.lua` – the body and legs of the IK arms mode: copies of your outfit that follow the game's animation, put upright under the headset.
- `physical_bow.lua` – drawing the bow by hand, the arrow's path and the landing point reticule. The hand pose on the string is in `data/physical_bow_hand.json`.
- `physical_throw.lua` – throwables in the hand, and throwing them with a swing.
- `radial_wheel.lua` – the ability wheel at the left hand. It uses the hand panels (UI_Panels) of my UEVR build.
- `vr_tutorial.lua` – the VR tutorial: its gesture and when it may open. The pages are in `data/tutorial/`.
- `shield_straps.lua` – the leather grips on the back of the shield.
- `npc_gaze.lua` – conversations: NPCs look at the headset, and the cameras that film your character stay on the NPC.
- `no_lunge.lua` – removes the dash toward the target from attacks.
- `inventory_gesture.lua` – the shoulder gesture. It sends the I key through `luakey.dll`.

A few small Avowed patches sit in the libs on top of jbusfield's framework (named crosshair widget lookup, swipe strength ceiling, camera cleanup on level change, the montage attachment rows, and the IK forearm twist that keeps the wrists from pinching).
