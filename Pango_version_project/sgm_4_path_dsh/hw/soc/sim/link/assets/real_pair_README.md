# Real camera pair inputs (640x480)

用户确认：这不是拍屏/屏幕照片，而是真实相机像对输入（640×480，左右各一帧），用作
RAW→rectification→SGM 全链路的功能测试输入。此前本文件里关于“HDMI 屏摄照片裁剪”的
来源描述不准确，已更正；以用户现场采集说明为准。

- 左侧：`real_left_640x480.png`（640×480 RGB）
  sha256 `09ab6f341a1934e7f1fd13c09546789a7cd69b02231157c406183afe4199d2e5`
- 右侧：`real_right_640x480.png`（640×480 RGB）
  sha256 `30b88aae02eb682c90c79e8f4a9b1cacde8a742042056243b5286549a92ffcb9`

Notes:
- 这对输入**未做真实极线校正**：`full_rtl` 基线使用 identity LUT（dx=dy=0），左右图存在约
  2 px 全局垂直失配；直接跑 SGM/MATLAB 输出噪声较大，适合做 RTL↔MATLAB 的逐位功能等价，
  不适合作为视觉质量验收。
- 用 `Reference_project/PGL50H/calibration/stereo_calibration_results.mat` 的 `stereoParams`
  在 MATLAB 中调用 `rectifyStereoImages(..., 'OutputView','valid')` 可去除垂直失配并明显改善
  视差结构（详见 `hw/soc/sim/reports/acceptance_v0p17/figures/15_matlab_diagnosis_realpair.png`）。
- 视觉验收的 clean 像对及 MATLAB/RTL 对比见 `hw/soc/sim/reports/acceptance_v0p17/`。
- 期望的 MATLAB/RTL D64 golden 在 `real_pair_d64/`；其生成脚本为
  `hw/soc/tools/real_pair_golden.py` + `Bench/datapath/ref_model.py`。
