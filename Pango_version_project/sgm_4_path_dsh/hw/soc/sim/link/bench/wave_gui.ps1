# SoC Link Bench - temporary waveform viewer launcher (ModelSim WLF View).
#
# Why ModelSim: GTKWave 3.3.116 (GTK3) opens as a blank white window under this
# machine's WSLg, so this script uses ModelSim's native Windows WLF viewer instead.
#
# Pipeline:
#   wave_gui.sh (WSL): trace-enabled Verilator sim -> FST in /dev/shm (RAM)
#                      -> fst2vcd + sanitize -> VCD (WSL temp, deleted after use)
#   PowerShell:        vcd2wlf -> WLF in %TEMP%\soclink_wave (deleted when closed)
#                      -> vsim.exe -view wave.wlf -do wave.do
#   ModelSim GUI opens the "Wave" window with the key signals already added.
#
# Usage (PowerShell):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "...\bench\wave_gui.ps1"
# Options:
#   -Mode e2e|boot   default e2e (first RAW display window, 300us at 17.65-17.95 ms)
#   -StartNs N       absolute sim time in ns to start tracing
#   -EndNs N         absolute sim time in ns to stop simulation (0 = natural end)
#   -NoBuild         reuse the trace-enabled Verilator binary in WSL
#   -Keep            keep temp WLF/%TEMP% dir after closing ModelSim
param(
    [ValidateSet('e2e','boot')][string]$Mode = 'e2e',
    [string]$StartNs = '',
    [string]$EndNs = '',
    [switch]$NoBuild,
    [switch]$Keep
)
$ErrorActionPreference = 'Stop'
if ($StartNs -eq '') { if ($Mode -eq 'e2e') { $StartNs = '17650000' } else { $StartNs = '0' } }
if ($EndNs -eq '')   { if ($Mode -eq 'e2e') { $EndNs = '17950000' } else { $EndNs = '1000000' } }

$wslScript = '/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh'
$wargs = @('-d', 'Ubuntu', '--', 'bash', $wslScript, '--mode', $Mode, '--start-ns', $StartNs, '--end-ns', $EndNs)
if ($NoBuild) { $wargs += '--no-build' }
& wsl.exe @wargs
if ($LASTEXITCODE -ne 0) { Write-Host "[wave] WSL stage failed (exit $LASTEXITCODE)"; exit $LASTEXITCODE }

$uncVcd = '\\wsl.localhost\Ubuntu\root\sgm_sim\link\wave_build\soclink_wave.vcd'
if (-not (Test-Path -LiteralPath $uncVcd)) { Write-Host "[wave] VCD not found at $uncVcd"; exit 1 }

$tmp = Join-Path $env:TEMP 'soclink_wave'
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
Get-ChildItem -LiteralPath $tmp -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
$wlf = Join-Path $tmp 'wave.wlf'
$do  = Join-Path $tmp 'wave.do'

$inv = [Globalization.CultureInfo]::InvariantCulture
$startUs = ([double]$StartNs / 1000.0).ToString($inv)
$endUs   = ([double]$EndNs / 1000.0).ToString($inv)

$waveDo = @'
proc aw {lbl path} {
  global n
  if {[catch {add wave -label $lbl $path} e]} {
    if {[catch {add wave $path} e2]} { puts "SKIP $path : $e2" } else { incr n }
  } else { incr n }
}
proc dv {txt} { if {[catch {add wave -divider $txt} e]} {} }
set n 0
dv "CLOCKS / DVP1"
aw aclk125 {/TOP/tb_soc_link/dut/aclk125}
aw pix_clk148m5 {/TOP/tb_soc_link/dut/pix_clk148m5}
aw cam1_pclk {/TOP/tb_soc_link/cmr_1_pclk}
aw cam1_vref {/TOP/tb_soc_link/cmr_1_vref}
aw cam1_href {/TOP/tb_soc_link/cmr_1_href}
aw cam1_din {/TOP/tb_soc_link/cmr_1_din}
dv "DVP1 CAPTURE (u_cam1_dvp)"
aw dvp_capturing {/TOP/tb_soc_link/dut/u_cam1_dvp/capturing}
aw dvp_line_cnt {/TOP/tb_soc_link/dut/u_cam1_dvp/line_cnt}
aw dvp_pix_cnt {/TOP/tb_soc_link/dut/u_cam1_dvp/pix_cnt}
aw dvp_wpush {/TOP/tb_soc_link/dut/u_cam1_dvp/wpush}
dv "CAM1 DMA (u_cam1_dma)"
aw dma_st {/TOP/tb_soc_link/dut/u_cam1_dma/st}
aw dma_bcnt {/TOP/tb_soc_link/dut/u_cam1_dma/bcnt}
aw dma_beat_idx {/TOP/tb_soc_link/dut/u_cam1_dma/beat_idx}
aw dma_wvalid_r {/TOP/tb_soc_link/dut/u_cam1_dma/wvalid_r}
aw dma_awvalid {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_awvalid}
aw dma_awready {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_awready}
aw dma_wvalid {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_wvalid}
aw dma_wready {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_wready}
aw dma_bvalid {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_bvalid}
aw dma_bready {/TOP/tb_soc_link/dut/u_cam1_dma/m_axi_bready}
dv "AXI INTERCONNECT"
aw ic_awvalid {/TOP/tb_soc_link/dut/ic_awvalid}
aw ic_awready {/TOP/tb_soc_link/dut/ic_awready}
aw ic_wvalid {/TOP/tb_soc_link/dut/ic_wvalid}
aw ic_wready {/TOP/tb_soc_link/dut/ic_wready}
aw ic_arvalid {/TOP/tb_soc_link/dut/ic_arvalid}
aw ic_arready {/TOP/tb_soc_link/dut/ic_arready}
aw ic_rvalid {/TOP/tb_soc_link/dut/ic_rvalid}
aw ic_rready {/TOP/tb_soc_link/dut/ic_rready}
aw ic_rlast {/TOP/tb_soc_link/dut/ic_rlast}
dv "FRAME MGR (u_frame_mgr)"
aw mgr_disp_acq {/TOP/tb_soc_link/dut/u_frame_mgr/disp_acq}
aw mgr_latest1_valid {/TOP/tb_soc_link/dut/u_frame_mgr/latest1_valid}
aw mgr_latest1 {/TOP/tb_soc_link/dut/u_frame_mgr/latest1}
aw mgr_hold_valid_l {/TOP/tb_soc_link/dut/u_frame_mgr/hold_valid_l}
aw mgr_hold_slot_l {/TOP/tb_soc_link/dut/u_frame_mgr/hold_slot_l}
aw mgr_dhold_vl {/TOP/tb_soc_link/dut/u_frame_mgr/dhold_vl}
aw mgr_dhold_l {/TOP/tb_soc_link/dut/u_frame_mgr/dhold_l}
dv "DISPLAY FETCH (u_disp_fetch)"
aw fetch_fst {/TOP/tb_soc_link/dut/u_disp_fetch/fst}
aw fetch_target {/TOP/tb_soc_link/dut/u_disp_fetch/target}
aw fetch_cur_line {/TOP/tb_soc_link/dut/u_disp_fetch/cur_line}
aw fetch_prepared_line {/TOP/tb_soc_link/dut/u_disp_fetch/prepared_line}
aw fetch_arvalid {/TOP/tb_soc_link/dut/u_disp_fetch/m_axi_arvalid}
aw fetch_arready {/TOP/tb_soc_link/dut/u_disp_fetch/m_axi_arready}
aw fetch_rvalid {/TOP/tb_soc_link/dut/u_disp_fetch/m_axi_rvalid}
aw fetch_rready {/TOP/tb_soc_link/dut/u_disp_fetch/m_axi_rready}
aw fetch_ready_tog {/TOP/tb_soc_link/dut/u_disp_fetch/ready_tog}
aw fetch_we_l {/TOP/tb_soc_link/dut/u_disp_fetch/we_l}
aw fetch_wbank {/TOP/tb_soc_link/dut/u_disp_fetch/wbank}
dv "DISPLAY OUT (u_disp_out)"
aw disp_de_q {/TOP/tb_soc_link/dut/u_disp_out/de_q}
aw disp_vs_q {/TOP/tb_soc_link/dut/u_disp_out/vs_q}
aw disp_hs_q {/TOP/tb_soc_link/dut/u_disp_out/hs_q}
aw disp_xpos {/TOP/tb_soc_link/dut/u_disp_out/xpos}
aw disp_ypos {/TOP/tb_soc_link/dut/u_disp_out/ypos}
aw disp_vcnt {/TOP/tb_soc_link/dut/u_disp_out/vcnt}
aw disp_en_l {/TOP/tb_soc_link/dut/u_disp_out/disp_en_l}
aw disp_avail_l {/TOP/tb_soc_link/dut/u_disp_out/avail_l}
aw disp_in_l {/TOP/tb_soc_link/dut/u_disp_out/in_l}
aw disp_rsel {/TOP/tb_soc_link/dut/u_disp_out/rsel}
aw disp_pix565 {/TOP/tb_soc_link/dut/u_disp_out/pix565}
dv "TMDS (u_rgb2tmds)"
aw tmds_raw0 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataoutraw[0]}
aw tmds_raw1 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataoutraw[1]}
aw tmds_raw2 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataoutraw[2]}
aw tmds_pdata0 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataout[0]}
aw tmds_pdata1 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataout[1]}
aw tmds_pdata2 {/TOP/tb_soc_link/dut/u_disp_out/u_rgb2tmds/pdataout[2]}
if {[catch {view wave} e]} { puts "ERR view wave: $e" }
if {[catch {configure wave -signalnamewidth 2} e]} {}
if {[catch {wave zoom range __START_US__us __END_US__us} e]} { puts "ERR zoom: $e" }
'@
$waveDo = $waveDo.Replace('__START_US__', $startUs).Replace('__END_US__', $endUs)
[IO.File]::WriteAllText($do, ($waveDo -replace "`r`n","`n"), [Text.UTF8Encoding]::new($false))

Write-Host "[wave] vcd2wlf: VCD(49MB-class) -> WLF ..."
$vout = & 'C:\modeltech64_2020.4\win64\vcd2wlf.exe' $uncVcd $wlf 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $vout -match 'Error') { Write-Host "[wave] vcd2wlf failed:"; Write-Host $vout; exit 1 }
if (-not (Test-Path -LiteralPath $wlf) -or (Get-Item -LiteralPath $wlf).Length -lt 100000) { Write-Host "[wave] WLF missing/too small"; exit 1 }
Write-Host ("[wave] WLF: {0:N1} MB" -f ((Get-Item -LiteralPath $wlf).Length / 1MB))
# delete intermediate VCD right away (WSL temp)
& wsl.exe -d Ubuntu -- bash -c 'rm -f /root/sgm_sim/link/wave_build/soclink_wave.vcd' | Out-Null

Write-Host "[wave] opening ModelSim (WLF View) ..."
Write-Host "[wave] A 'Wave' window with key signals will appear. Close ModelSim (File -> Exit) to finish and delete temp files."
$p = Start-Process -FilePath 'C:\modeltech64_2020.4\win64\vsim.exe' -ArgumentList @('-view', $wlf, '-do', 'wave.do') -WorkingDirectory $tmp -PassThru
$p.WaitForExit()
Start-Sleep -Milliseconds 500

if (-not $Keep) {
    Get-ChildItem -LiteralPath $tmp -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Write-Host "[wave] ModelSim closed; temp WLF removed ($tmp, not kept)."
} else {
    Write-Host "[wave] ModelSim closed; temp files kept in $tmp (use -Keep)."
}
exit 0
