# Real camera pair inputs (from user's PGL50 prototype + HDMI capture)

Source: user-provided photos of the prototype display (Windows screen photo), dated 2026-12-24.
Chosen source for the stereo pair: `WIN_20261224_16_57_45_Pro.jpg`
(attachment sha256 `bc10124662960456134aede3c7fe8378b41f1de19b3af43cf85b84c5c8839a3c`, 2560x1440).

The photo shows the prototype output: left 640x480 (top-left), right 640x480 (top-right),
and a prototype diagnostic/red-gray view (bottom-left, not used).

Extraction (deterministic, no content editing):
- left region bbox in 2560x1440 photo: x=214..1069, y=44..683
- right region bbox: x=1496..2349, y=44..683
- crop 2 px inner border from each region, then Lanczos resize to 640x480 RGB PNG
- output:
  - `real_left_640x480.png` sha256 `09ab6f341a1934e7f1fd13c09546789a7cd69b02231157c406183afe4199d2e5` (640x480 RGB)
  - `real_right_640x480.png` sha256 `30b88aae02eb682c90c79e8f4a9b1cacde8a742042056243b5286549a92ffcb9` (640x480 RGB)

Notes:
- These are camera captures of the user's real scene (unrectified), downscaled from a photo of the
  HDMI monitor. Moire/sensor noise/color cast are present; they are **functional** test inputs,
  not quantitative image-quality/metrology references.
- The prototype output shown is unrectified raw camera view (user's statement), so the pair is
  suitable as RAW input to exercise rectification (identity LUT first) and the SGM/full chain.
- The bottom-left red/gray diagnostic view was not used as input.
