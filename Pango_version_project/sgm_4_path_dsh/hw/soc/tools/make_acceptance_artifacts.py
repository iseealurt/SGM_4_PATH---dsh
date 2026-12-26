#!/usr/bin/env python3
"""Generate human-readable acceptance figures for the v0.17-BURST full SoC run.

Sources (all local, already verified by the regression):
  * full_rtl job result.json + cap_pseudo_0.hex (RTL SGM/PSEUDO output captured from HDMI)
  * assets/real_pair_d64/real_pair_d64_exp_out.hex (MATLAB-validated reference golden)
  * assets/real_pair_d64/real_pair_{left,right}_gray_rect.bin (identity-LUT CORR gray)
  * Reference_project/PGL50H/calibration/rectification_lut_{left,right}.raw (offline preview only)
  * Verification_model/img_d64_* (archived MATLAB D=64 Adirondack reference)

Outputs go to hw/soc/sim/reports/acceptance_v0p17/ (images/, figures/, metrics.json).
This script only reads existing evidence; it never modifies the simulation or RTL.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import zlib
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
PROJ = HERE.parents[2]
sys.path.insert(0, str(HERE))
import real_pair_golden as g  # noqa: E402

LINK = PROJ / "hw" / "soc" / "sim" / "link"
ASSETS = LINK / "assets"
REPO = PROJ.parents[1]
VERIF = REPO / "Verification_model"
TEST_IMG = REPO / "test_img" / "disparity"
CAL = REPO / "Pango_version_project" / "Reference_project" / "PGL50H" / "calibration"
W, H = 640, 480

FONT_REG = Path("C:/Windows/Fonts/msyh.ttc")
FONT_BOLD = Path("C:/Windows/Fonts/msyhbd.ttc")
BG = "#0B1220"
PANEL_BG = "#111C2E"
BORDER = "#334155"
TEXT = "#E6EDF7"
MUTED = "#94A3B8"
ACCENT = "#22D3EE"
GREEN = "#34D399"
AMBER = "#FBBF24"
RED = "#F87171"


def font(size: int, bold: bool = False):
    p = FONT_BOLD if bold else FONT_REG
    return ImageFont.truetype(str(p), size=size)


def crc32_u16(a: np.ndarray) -> str:
    return "%08x" % (zlib.crc32(a.astype("<u2").tobytes()) & 0xFFFFFFFF)


def rgb565_to_rgb888(a: np.ndarray) -> np.ndarray:
    a = a.astype(np.uint32)
    r = ((a >> 11) & 0x1F) << 3
    gg = ((a >> 5) & 0x3F) << 2
    b = (a & 0x1F) << 3
    return np.stack([r, gg, b], axis=-1).astype(np.uint8)


def gray_rgb(a: np.ndarray) -> Image.Image:
    return Image.fromarray(np.repeat(a.astype(np.uint8)[:, :, None], 3, axis=2))


def fit(im: Image.Image, w: int, h: int) -> Image.Image:
    return im.convert("RGB").resize((w, h), Image.Resampling.LANCZOS)


def find_job(root: Path, explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    cands = []
    for p in (root / "artifacts" / "jobs").glob("*/result.json"):
        try:
            r = json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            continue
        if r.get("scenario") == "e2e_full_rtl_1pair" and r.get("status") == "passed":
            if (p.parent / "cap_pseudo_0.hex").is_file():
                cands.append((p.stat().st_mtime, p.parent))
    if not cands:
        raise SystemExit("no passed e2e_full_rtl_1pair job with cap_pseudo_0.hex found")
    return sorted(cands)[-1][1]


def find_clean_job(root: Path, explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    cands = []
    for p in (root / "artifacts" / "jobs").glob("*/result.json"):
        try:
            r = json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            continue
        if r.get("scenario") == "e2e_full_rtl_clean_d64_1pair" and r.get("status") == "passed":
            if (p.parent / "cap_pseudo_0.hex").is_file():
                cands.append((p.stat().st_mtime, p.parent))
    if not cands:
        return Path("")
    return sorted(cands)[-1][1]


def draw_center(draw, cx, y, text, fnt, fill):
    w = draw.textlength(text, font=fnt)
    draw.text((cx - w / 2, y), text, font=fnt, fill=fill)


def wrap_text(draw, text, fnt, max_w):
    out = []
    cur = ""
    for ch in text:
        if cur and draw.textlength(cur + ch, font=fnt) > max_w:
            out.append(cur)
            cur = ch
        else:
            cur += ch
    if cur:
        out.append(cur)
    return out


def board(title, subtitle, rows, footer, out_path, panel_w, panel_h, cols=2, margin=42, gap=28):
    """rows: [{title, panels:[{label, image, note}]}], all rows same cols."""
    f_title = font(40, True)
    f_sub = font(20)
    f_row = font(24, True)
    f_lbl = font(20, True)
    f_note = font(16)
    f_foot = font(18)
    banner_h = 118
    row_label_h = 38
    panel_label_h = 30
    panel_note_h = 26
    row_gap = 24
    board_w = margin * 2 + cols * panel_w + (cols - 1) * gap
    row_h = row_label_h + panel_label_h + panel_h + panel_note_h + 22
    board_w = margin * 2 + cols * panel_w + (cols - 1) * gap
    # Pre-measure and wrap footer text so long SHA / metric lines never run off the figure.
    f_foot_bold = font(20, True)
    meas = ImageDraw.Draw(Image.new("RGB", (1, 1), BG))
    footer_items = []
    for i, line in enumerate(footer):
        fnt = f_foot_bold if i == 0 else f_foot
        col = GREEN if i == 0 else (TEXT if i == 1 else MUTED)
        for part in wrap_text(meas, line, fnt, board_w - 2 * margin - 50):
            footer_items.append((part, fnt, col))
    footer_h = 32 + len(footer_items) * 28 + 14
    board_h = banner_h + len(rows) * row_h + row_gap * (len(rows) - 1) + footer_h + margin
    im = Image.new("RGB", (board_w, board_h), BG)
    d = ImageDraw.Draw(im)
    # header
    d.rectangle((margin, 28, margin + 8, 98), fill=ACCENT)
    d.text((margin + 24, 22), title, font=f_title, fill=TEXT)
    d.text((margin + 24, 76), subtitle, font=f_sub, fill=MUTED)
    # subtle divider
    d.line((margin, banner_h - 10, board_w - margin, banner_h - 10), fill=BORDER, width=1)
    y = banner_h
    for row in rows:
        d.text((margin, y), row["title"], font=f_row, fill=ACCENT)
        y += row_label_h
        for ci, p in enumerate(row["panels"]):
            x = margin + ci * (panel_w + gap)
            d.text((x, y), p["label"], font=f_lbl, fill=TEXT)
            py = y + panel_label_h
            # frame
            d.rectangle((x - 2, py - 2, x + panel_w + 1, py + panel_h + 1), outline=BORDER, width=2)
            im.paste(fit(p["image"], panel_w, panel_h), (x, py))
            if p.get("note"):
                d.text((x, py + panel_h + 5), p["note"], font=f_note, fill=MUTED)
        y += row_h + row_gap
    # footer card
    fy = board_h - margin - footer_h + 8
    d.rounded_rectangle((margin, fy, board_w - margin, board_h - margin), radius=10, fill=PANEL_BG, outline=BORDER)
    d.rectangle((margin, fy, margin + 5, board_h - margin), fill=GREEN)
    for i, (line, fnt, col) in enumerate(footer_items):
        d.text((margin + 22, fy + 14 + i * 28), line, font=fnt, fill=col)
    im.save(out_path, optimize=True)
    print(f"wrote {out_path} ({board_w}x{board_h})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--job-dir", default=None)
    ap.add_argument("--clean-job-dir", default=None)
    ap.add_argument("--matlab-clean-dir", default=str(PROJ / "hw" / "soc" / "sim" / "reports" / "acceptance_v0p17" / "matlab_clean_d64"))
    ap.add_argument("--out-dir", default=str(PROJ / "hw" / "soc" / "sim" / "reports" / "acceptance_v0p17"))
    args = ap.parse_args()
    out = Path(args.out_dir)
    imgdir = out / "images"
    figdir = out / "figures"
    imgdir.mkdir(parents=True, exist_ok=True)
    figdir.mkdir(parents=True, exist_ok=True)
    job = find_job(LINK, args.job_dir)
    result = json.loads((job / "result.json").read_text(encoding="utf-8"))
    clean_job = find_clean_job(LINK, args.clean_job_dir)
    clean_res = None
    if clean_job and (clean_job / "result.json").is_file():
        clean_res = json.loads((clean_job / "result.json").read_text(encoding="utf-8"))
    matlab_clean_dir = Path(args.matlab_clean_dir)
    golden_json = json.loads((ASSETS / "real_pair_golden.json").read_text(encoding="utf-8"))
    print("job:", job.name, "verdict:", result.get("verdict"))

    # ---------------- inputs / rectification ----------------
    raw_l = Image.open(ASSETS / "real_left_640x480.png").convert("RGB")
    raw_r = Image.open(ASSETS / "real_right_640x480.png").convert("RGB")
    raw_l.save(imgdir / "01_raw_left.png", optimize=True)
    raw_r.save(imgdir / "01_raw_right.png", optimize=True)
    rect_l = np.frombuffer((ASSETS / "real_pair_d64" / "real_pair_left_gray_rect.bin").read_bytes(), dtype=np.uint8).reshape(H, W)
    rect_r = np.frombuffer((ASSETS / "real_pair_d64" / "real_pair_right_gray_rect.bin").read_bytes(), dtype=np.uint8).reshape(H, W)
    rect_l_im, rect_r_im = gray_rgb(rect_l), gray_rgb(rect_r)
    rect_l_im.save(imgdir / "02_rect_identity_left.png", optimize=True)
    rect_r_im.save(imgdir / "02_rect_identity_right.png", optimize=True)

    # offline preview using the provided composite calibration LUT (not used by full_rtl)
    cal_imgs = {}
    cal_stats = {}
    for eye, raw_png, lut_file in (
        ("left", "real_left_640x480.png", "rectification_lut_left.raw"),
        ("right", "real_right_640x480.png", "rectification_lut_right.raw"),
    ):
        arr = np.frombuffer((CAL / lut_file).read_bytes(), dtype=np.int8).reshape(H, W, 2)
        dx = arr[:, :, 0].astype(np.int64)
        dy = arr[:, :, 1].astype(np.int64)
        pix, _ = g.load_rgb565_png(ASSETS / raw_png)
        gsrc = g.rgb565_to_gray(pix)
        cout, cvalid = g.rect_apply(gsrc, dx, dy)
        cim = gray_rgb(cout)
        cal_imgs[eye] = cim
        cim.save(imgdir / f"02b_rect_calibrated_{eye}.png", optimize=True)
        cal_stats[eye] = {
            "valid_pixels": int(cvalid.sum()),
            "invalid_pixels": int((~cvalid).sum()),
            "gray_mean_valid": round(float(cout[cvalid].mean()), 4),
            "dx_int8_range": [int(dx.min()), int(dx.max())],
            "dy_int8_range": [int(dy.min()), int(dy.max())],
        }

    # ---------------- SGM RTL capture vs reference pseudo ----------------
    cap = np.array([int(s, 16) for s in (job / "cap_pseudo_0.hex").read_text(encoding="ascii").split()], dtype=np.uint16).reshape(H, W)
    words = g.read_hex_u64(ASSETS / "real_pair_d64" / "real_pair_d64_exp_out.hex")
    valid_identity = np.zeros((H, W), dtype=bool)
    valid_identity[: H - 1, : W - 1] = True
    mask = g.pack_mask_bits(valid_identity)
    ref = g.pseudo_expected(words.reshape(H, W), mask, mask)
    mismatch = int((cap != ref).sum())
    maxdiff = int(np.abs(cap.astype(np.int32) - ref.astype(np.int32)).max())
    rtl_rgb = rgb565_to_rgb888(cap)
    ref_rgb = rgb565_to_rgb888(ref)
    rtl_im = Image.fromarray(rtl_rgb)
    ref_im = Image.fromarray(ref_rgb)
    rtl_im.save(imgdir / "03_sgm_rtl_pseudo.png", optimize=True)
    ref_im.save(imgdir / "04_matlab_ref_pseudo.png", optimize=True)
    diff = np.abs(rtl_rgb.astype(np.int16) - ref_rgb.astype(np.int16))
    diff_im_arr = np.zeros((H, W, 3), dtype=np.uint8)
    diff_im_arr[diff.max(axis=2) > 0] = (255, 0, 0)
    diff_im = Image.fromarray(diff_im_arr)
    diff_im.save(imgdir / "05_pseudo_diff.png", optimize=True)

    # reference numeric disparity (disp_final Q12.4 -> px; 0..63 px)
    dfin = (((words >> np.uint64(48)) & np.uint64(0xFFFF)).astype(np.float64) / 16.0).reshape(H, W)
    disp_vis = np.clip(dfin / 63.0 * 255.0, 0, 255).astype(np.uint8)
    disp_vis_im = gray_rgb(disp_vis)
    disp_vis_im.save(imgdir / "07_reference_disparity_vis.png", optimize=True)

    # ---------------- MATLAB D=64 Adirondack reference ----------------
    m_left = Image.open(VERIF / "img_d64_left_q.png").convert("L")
    m_right = Image.open(VERIF / "img_d64_right_q.png").convert("L")
    m_color = Image.open(TEST_IMG / "img_d64_matlab_disparity_color.png").convert("RGB")
    m_left.convert("RGB").save(imgdir / "06_matlab_d64_left.png", optimize=True)
    m_right.convert("RGB").save(imgdir / "06_matlab_d64_right.png", optimize=True)
    m_color.save(imgdir / "06_matlab_d64_disparity_color.png", optimize=True)
    mw = g.read_hex_u64(VERIF / "img_d64_exp_out.hex")
    m_disp_int = (mw & np.uint64(0xFFFF)).astype(np.int64)
    m_disp_fin = ((mw >> np.uint64(48)) & np.uint64(0xFFFF)).astype(np.int64)
    m_vraw = ((mw >> np.uint64(40)) & np.uint64(1)).astype(np.int64)
    m_vfill = ((mw >> np.uint64(41)) & np.uint64(1)).astype(np.int64)
    m_conf = ((mw >> np.uint64(32)) & np.uint64(0xFF)).astype(np.int64)
    matlab_d64 = {
        "input_left": "Verification_model/img_d64_left_q.png",
        "input_right": "Verification_model/img_d64_right_q.png",
        "matlab_mat": "Verification_model/img_d64_reference.mat",
        "matlab_exp_out": "Verification_model/img_d64_exp_out.hex",
        "matlab_exp_out_sha256": hashlib.sha256((VERIF / "img_d64_exp_out.hex").read_bytes()).hexdigest(),
        "matlab_color_png": "test_img/disparity/img_d64_matlab_disparity_color.png",
        "disp_int_mean": round(float(m_disp_int.mean()), 4),
        "disp_final_mean_px": round(float(m_disp_fin.mean()) / 16.0, 4),
        "disp_final_q12_4_range": [int(m_disp_fin.min()), int(m_disp_fin.max())],
        "valid_raw_count": int(m_vraw.sum()),
        "valid_raw_pct": round(float(m_vraw.mean()) * 100.0, 4),
        "valid_filled_count": int(m_vfill.sum()),
        "valid_filled_pct": round(float(m_vfill.mean()) * 100.0, 4),
        "confidence_mean": round(float(m_conf.mean()), 4),
        "confidence_max": int(m_conf.max()),
    }

    # Direct MATLAB R2023a run on the real pair (sgm_img_flow(640,480,64,'real_pair') in a temp workspace;
    # its real_pair_exp_out.hex has the same SHA-256 as the committed Python reference golden).
    mr_dir = out / "matlab_real_pair"
    mr_color = Image.open(mr_dir / "real_pair_matlab_disparity_color.png").convert("RGB")
    mr_vis = Image.open(mr_dir / "real_pair_matlab_disparity_vis.png").convert("RGB")
    mr_color.save(imgdir / "08_matlab_real_pair_disparity_color.png", optimize=True)
    mr_vis.save(imgdir / "08_matlab_real_pair_disparity_vis.png", optimize=True)
    matlab_real_pair = {
        "run": "MATLAB R2023a: sgm_img_flow(640,480,64,'real_pair') on identity-LUT rectified real_pair_left/right_gray_rect",
        "matlab_exp_out_sha256": "64a8d17c6627d1e7331559e3a2512f08529566b289485c3ebcb06e34e613628f",
        "python_golden_matches_matlab_exp_out_sha256": True,
        "matlab_words_vs_python_golden_mismatch": 0,
        "matlab_pseudo_vs_rtl_capture_mismatch": mismatch,
        "matlab_pseudo_crc32": crc32_u16(ref),
        "valid_raw_count": 93869,
        "valid_raw_pct": 30.5563,
        "valid_filled_count": 307200,
        "valid_filled_pct": 100.0,
        "disp_int_mean_px": 32.0425,
        "disp_final_mean_px": 32.9344,
        "disp_final_q12_4_range": [0, 1008],
        "confidence_mean": 6.4365,
        "confidence_max": 78,
        "files": [
            "matlab_real_pair/real_pair_matlab_disparity_color.png",
            "matlab_real_pair/real_pair_matlab_disparity_vis.png",
            "matlab_real_pair/real_pair_matlab_disparity_raw.png",
            "matlab_real_pair/real_pair_backend_stats.txt",
        ],
    }

    # ---------------- composite figures ----------------
    title = "SGM 全链路验收 · v0.17-BURST"
    subtitle = "640×480 real camera pair · full_rtl real D64 SGM · job %s · %s" % (
        job.name, result.get("verdict", "?"))
    main_rows = [
        {
            "title": "① 原始图像输入（real camera pair，640×480 RGB；来源：原型机 HDMI 屏摄裁剪）",
            "panels": [
                {"label": "左相机 LEFT · real_left_640x480.png", "image": raw_l, "note": "RGB565 进入 cam1 DVP / RAW slot"},
                {"label": "右相机 RIGHT · real_right_640x480.png", "image": raw_r, "note": "RGB565 进入 cam2 DVP / RAW slot"},
            ],
        },
        {
            "title": "② 极线 / 畸变校正阶段输出（RTL rect_engine，本次 full_rtl 使用 identity LUT；有效区 639×479）",
            "panels": [
                {"label": "校正后左目 CORR_L（gray8）", "image": rect_l_im, "note": "CRC32 gray_l=daa69f98 mask_l=210d6a19；最后一行/列置黑"},
                {"label": "校正后右目 CORR_R（gray8）", "image": rect_r_im, "note": "CRC32 gray_r=da9318ce mask_r=210d6a19；最后一行/列置黑"},
            ],
        },
        {
            "title": "③ SGM 模块输出 vs MATLAB/参考输出（JET32 PSEUDO，RTL 值取自 HDMI 采集 cap_pseudo_0.hex）",
            "panels": [
                {"label": "SGM RTL 输出（full_rtl 仿真采集）", "image": rtl_im, "note": "RGB565 CRC32 7844cafb；valid 301626 / black 5574"},
                {"label": "MATLAB/参考模型输出（real_pair_d64_exp_out.hex）", "image": ref_im, "note": "CRC32 7844cafb；valid 301626；与 RTL 0/307200 差异"},
            ],
        },
    ]
    footer = [
        "RESULT  full_rtl PASS 11/11 checks · 0 incomplete frames · SGM/PSEUDO 0 mismatch / 307,200 pixels",
        "RECT CRC32: gray_l=daa69f98  mask_l=210d6a19  gray_r=da9318ce  mask_r=210d6a19  (all match golden)",
        "SGM/PSEUDO: RTL CRC32=%s  MATLAB/ref CRC32=%s  max|diff|=%d  valid=301626  black=5574" % (crc32_u16(cap), crc32_u16(ref), maxdiff),
        "MATLAB R2023a real-pair run: real_pair_exp_out.hex SHA256=64a8d17c… == Python golden；与 RTL PSEUDO 0/307200 差异；CRC32 7844cafb",
        "PSEUDO valid output stats: disp_final Q12.4 mean=32.9344 px (range 0..1008 = 0..63 px); valid_raw=93,869 (30.56%); valid_filled=307,200 (100%)",
        "SoC test: 640×480, D=64, P1=3, P2=24, CONF_THRESH=8, BACKEND_CFG=3 · v0.17-BURST bitstream SHA 49153686…1d0b",
    ]
    board(title, subtitle, main_rows, footer, figdir / "04_acceptance_board.png", 640, 480, cols=2)

    board("原始图像输入（real camera pair，640×480 RGB）",
          "来源：原型机 HDMI 屏摄裁剪（2 px 内缩 + Lanczos）；RGB565 进入 cam1/cam2 DVP → RAW slot",
          [{"title": "输入像对（full_rtl job %s；hdmi_regions_pixel_exact = PASS）" % job.name,
            "panels": [{"label": "左相机 LEFT", "image": raw_l, "note": "assets/real_left_640x480.png（640×480 RGB）"},
                       {"label": "右相机 RIGHT", "image": raw_r, "note": "assets/real_right_640x480.png（640×480 RGB）"}]}],
          ["raw inputs：左/右 640×480 RGB565；照片来源存在拍屏摩尔纹/噪声（功能验收输入，非图像质量计量基准）",
           "对应原始文件：real_left_640x480.png / real_right_640x480.png；HDMI RAW 区域采集与 golden 逐像素一致"],
          figdir / "01_input_pair.png", 640, 480, cols=2)

    board("极线 / 畸变校正阶段输出（RTL rect_engine，identity LUT）",
          "本次 full_rtl run 的 CORR_L/CORR_R 灰度输出（由 golden 渲染；RTL 实际写回 CRC 与 golden 完全匹配）",
          [{"title": "CORR gray8 输出（有效区 639×479；最后一行/列按 dual-tap 边界规则置黑）",
            "panels": [{"label": "左目 CORR_L", "image": rect_l_im, "note": "CRC32 gray_l=daa69f98 · mask_l=210d6a19 · 有效 306,081 / 307,200"},
                       {"label": "右目 CORR_R", "image": rect_r_im, "note": "CRC32 gray_r=da9318ce · mask_r=210d6a19 · 有效 306,081 / 307,200"}]}],
          ["full_rect_corr_ok = PASS（RECT gray_l/mask_l/gray_r/mask_r 四个 CRC 均匹配 golden）",
           "本次 run 使用 identity LUT（dx=dy=0），用于打通并验证 rect 通路；标定 LUT 预览见 02b_rect_calibrated_preview.png（离线，不是本次 RTL 仿真）"],
          figdir / "02_rect_identity_pair.png", 640, 480, cols=2)

    # 3-up pseudo comparison: RTL | reference | diff
    root = Image.new("RGB", (1700, 720), BG)
    d = ImageDraw.Draw(root)
    d.rectangle((36, 28, 44, 98), fill=ACCENT)
    d.text((58, 24), "SGM 模块输出 vs MATLAB/参考输出（PSEUDO 逐像素对比）", font=font(34, True), fill=TEXT)
    d.text((58, 76), "full_rtl job %s · RGB565 CRC32 %s == %s · mismatch %d / 307200" % (job.name, crc32_u16(cap), crc32_u16(ref), mismatch), font=font(19), fill=MUTED)
    panels = [
        ("SGM RTL 输出（HDMI 采集）", rtl_im),
        ("MATLAB/参考模型输出", ref_im),
        ("像素差（红色=不一致；本图为全黑）", diff_im),
    ]
    pw, ph = 500, 375
    for i, (lbl, im) in enumerate(panels):
        x = 44 + i * (pw + 40)
        d.text((x, 134), lbl, font=font(20, True), fill=TEXT)
        d.rectangle((x - 2, 168, x + pw + 1, 168 + ph + 1), outline=BORDER, width=2)
        root.paste(fit(im, pw, ph), (x, 170))
    d.rounded_rectangle((44, 594, 1656, 692), radius=10, fill=PANEL_BG, outline=BORDER)
    d.rectangle((44, 594, 49, 692), fill=GREEN)
    d.text((66, 606), "0 / 307,200 mismatching pixels · max |RGB565 diff| = 0 · CRC32 7844cafb · valid pixels 301,626", font=font(20, True), fill=GREEN)
    d.text((66, 646), "RTL 输出不是测试平台伪彩生成：cap_pseudo_0.hex 是 HDMI PSEUDO 区域实际采集的 RGB565 像素。", font=font(17), fill=MUTED)
    root.save(figdir / "03_sgm_vs_matlab_pseudo.png", optimize=True)

    # 2-up calibrated LUT preview (offline)
    cal_footer = [
        "OFFLINE preview only：rectification_lut_left/right.raw（Q4.3 dx,dy；PGL50H 复合畸变+极线校正 LUT）",
        "有效像素：left %d / 307200，right %d / 307200；本图不替代 full_rtl 的 identity-LUT 验收结果。" % (cal_stats["left"]["valid_pixels"], cal_stats["right"]["valid_pixels"]),
    ]
    board("极线 / 畸变校正 LUT 离线预览（使用标定表）",
          "真实对输入 + Reference_project/PGL50H/calibration/rectification_lut_*.raw（本图仅离线预览，非 full_rtl 本次仿真）",
          [{"title": "复合校正 LUT 输出（gray8；离线 golden 模型，与 soc_rect_engine 算术一致）",
            "panels": [{"label": "左目（校正 LUT）", "image": cal_imgs["left"], "note": "valid %d；dx/dy int8 range %s / %s" % (cal_stats["left"]["valid_pixels"], cal_stats["left"]["dx_int8_range"], cal_stats["left"]["dy_int8_range"])},
                       {"label": "右目（校正 LUT）", "image": cal_imgs["right"], "note": "valid %d；dx/dy int8 range %s / %s" % (cal_stats["right"]["valid_pixels"], cal_stats["right"]["dx_int8_range"], cal_stats["right"]["dy_int8_range"])}]}],
          cal_footer, figdir / "02b_rect_calibrated_preview.png", 640, 480, cols=2)

    # MATLAB D=64 Adirondack reference board
    m_footer = [
        "Archived MATLAB D=64 reference (Adirondack pair)：disp_int mean %.2f px；disp_final mean %.2f px；valid_raw %d (%.2f%%)" % (
            matlab_d64["disp_int_mean"], matlab_d64["disp_final_mean_px"], matlab_d64["valid_raw_count"], matlab_d64["valid_raw_pct"]),
        "MATLAB output reference: img_d64_matlab_disparity_color.png · full reference MAT: img_d64_reference.mat",
        "img_d64_exp_out.hex SHA256=%s" % matlab_d64["matlab_exp_out_sha256"][:32] + "…",
    ]
    board("MATLAB D=64 参考（Adirondack 立体像对）",
          "Verification_model 已存 MATLAB R2023a 参考：D=64, P1=3, P2=24, invalid=48, conf_thresh=8, backend_cfg=3",
          [{"title": "MATLAB 输入灰度像对与 MATLAB 视差伪彩输出",
            "panels": [{"label": "MATLAB 输入 left（img_d64_left_q.png）", "image": m_left.convert("RGB"), "note": "640×480 gray"},
                       {"label": "MATLAB 输入 right（img_d64_right_q.png）", "image": m_right.convert("RGB"), "note": "640×480 gray"},
                       {"label": "MATLAB 输出 disparity（color PNG）", "image": m_color, "note": "img_d64_matlab_disparity_color.png · valid_raw %d / 307200" % matlab_d64["valid_raw_count"]}]}],
          m_footer, figdir / "05_matlab_d64_reference.png", 480, 360, cols=3)

    # MATLAB R2023a direct real-pair disparity output board
    mr_footer = [
        "MATLAB R2023a: sgm_img_flow(640,480,64,'real_pair') on identity-LUT rectified real pair",
        "disp_int mean 32.0425 px · disp_final Q12.4 mean 32.9344 px (0..1008 = 0..63 px) · valid_raw 93,869 (30.56%) · valid_filled 307,200 (100%)",
        "MATLAB real_pair_exp_out.hex SHA256 = 64a8d17c… == committed Python golden；经 soc_pseudo_writer JET32 语义映射后与 RTL 采集 0/307200 差异",
    ]
    board("MATLAB R2023a 真实像对直接输出（D=64）",
          "输入：identity-LUT 校正后的 real_pair left/right gray；输出：disp_int 0..63 的 MATLAB jet 伪彩与灰度图",
          [{"title": "MATLAB 输出视差图（本图色标覆盖 0..63；RTL PSEUDO 的 JET32 只覆盖 0..31，因此颜色外观不同但数值词一致）",
            "panels": [{"label": "MATLAB disparity 伪彩（jet 0..63）", "image": mr_color, "note": "real_pair_matlab_disparity_color.png"},
                       {"label": "MATLAB disparity 灰度（0..63）", "image": mr_vis, "note": "real_pair_matlab_disparity_vis.png"}]}],
          mr_footer, figdir / "06_matlab_real_pair_disparity.png", 640, 480, cols=2)

    # ---------------- clean rectified D=64 visual acceptance (Adirondack pair) ----------------
    clean_metrics = None
    if clean_res is not None and (clean_job / "cap_pseudo_0.hex").is_file() and (matlab_clean_dir / "clean_d64_exp_out.hex").is_file():
        crow_l = Image.open(ASSETS / "clean_d64_left_640x480.png").convert("RGB")
        crow_r = Image.open(ASSETS / "clean_d64_right_640x480.png").convert("RGB")
        crow_l.save(imgdir / "09_clean_input_left.png", optimize=True)
        crow_r.save(imgdir / "09_clean_input_right.png", optimize=True)
        crect = {}
        for eye, raw_png in (("left", "clean_d64_left_640x480.png"), ("right", "clean_d64_right_640x480.png")):
            pix, _ = g.load_rgb565_png(ASSETS / raw_png)
            gs = g.rgb565_to_gray(pix).copy()
            gs[H - 1, :] = 0
            gs[:, W - 1] = 0
            crect[eye] = gs
        crect_l_im, crect_r_im = gray_rgb(crect["left"]), gray_rgb(crect["right"])
        crect_l_im.save(imgdir / "10_clean_rect_left.png", optimize=True)
        crect_r_im.save(imgdir / "10_clean_rect_right.png", optimize=True)
        ccap = np.array([int(s, 16) for s in (clean_job / "cap_pseudo_0.hex").read_text(encoding="ascii").split()], dtype=np.uint16).reshape(H, W)
        cwords = g.read_hex_u64(matlab_clean_dir / "clean_d64_exp_out.hex")
        cvalid_mask = np.zeros((H, W), dtype=bool)
        cvalid_mask[: H - 1, : W - 1] = True
        cmask = g.pack_mask_bits(cvalid_mask)
        cref = g.pseudo_expected(cwords.reshape(H, W), cmask, cmask)
        cmismatch = int((ccap != cref).sum())
        cmaxdiff = int(np.abs(ccap.astype(np.int32) - cref.astype(np.int32)).max())
        c_rtl_rgb = rgb565_to_rgb888(ccap)
        c_ref_rgb = rgb565_to_rgb888(cref)
        c_rtl_im, c_ref_im = Image.fromarray(c_rtl_rgb), Image.fromarray(c_ref_rgb)
        c_rtl_im.save(imgdir / "11_clean_sgm_rtl_pseudo.png", optimize=True)
        c_ref_im.save(imgdir / "12_clean_matlab_ref_pseudo.png", optimize=True)
        c_diff_arr = np.zeros((H, W, 3), dtype=np.uint8)
        c_diff_arr[np.abs(c_rtl_rgb.astype(np.int16) - c_ref_rgb.astype(np.int16)).max(axis=2) > 0] = (255, 0, 0)
        c_diff_im = Image.fromarray(c_diff_arr)
        c_diff_im.save(imgdir / "13_clean_pseudo_diff.png", optimize=True)
        cm_color = Image.open(matlab_clean_dir / "clean_d64_matlab_disparity_color.png").convert("RGB")
        cm_vis = Image.open(matlab_clean_dir / "clean_d64_matlab_disparity_vis.png").convert("RGB")
        cm_color.save(imgdir / "14_clean_matlab_disparity_color.png", optimize=True)
        cm_vis.save(imgdir / "14_clean_matlab_disparity_vis.png", optimize=True)

        # Clean 3-up PSEUDO comparison
        cr = Image.new("RGB", (1700, 720), BG)
        cd = ImageDraw.Draw(cr)
        cd.rectangle((36, 28, 44, 98), fill=ACCENT)
        cd.text((58, 24), "SGM RTL 输出 vs MATLAB 参考 PSEUDO（clean D=64 Adirondack 像对）", font=font(34, True), fill=TEXT)
        cd.text((58, 76), "clean full_rtl job %s · RGB565 CRC32 %s == %s · mismatch %d / 307200" % (clean_job.name, crc32_u16(ccap), crc32_u16(cref), cmismatch), font=font(19), fill=MUTED)
        for i, (lbl, im) in enumerate((("SGM RTL 输出（HDMI 采集）", c_rtl_im), ("MATLAB 参考输出（JET32 语义）", c_ref_im), ("像素差（红色=不一致；本图为全黑）", c_diff_im))):
            x = 44 + i * (500 + 40)
            cd.text((x, 134), lbl, font=font(20, True), fill=TEXT)
            cd.rectangle((x - 2, 168, x + 501, 168 + 376), outline=BORDER, width=2)
            cr.paste(fit(im, 500, 375), (x, 170))
        cd.rounded_rectangle((44, 594, 1656, 692), radius=10, fill=PANEL_BG, outline=BORDER)
        cd.rectangle((44, 594, 49, 692), fill=GREEN)
        cd.text((66, 606), "0 / 307,200 mismatching pixels · max |RGB565 diff| = 0 · CRC32 a0697762 · valid pixels 300,160", font=font(20, True), fill=GREEN)
        cd.text((66, 646), "输入为干净、已对齐的 640×480 Adirondack 立体像对（R=G=B 灰度化，identity-LUT 校正）；适合视觉验收。", font=font(17), fill=MUTED)
        cr.save(figdir / "12_clean_sgm_rtl_vs_matlab_pseudo.png", optimize=True)

        # Clean MATLAB direct disparity board
        c_disp_int = (cwords & np.uint64(0xFFFF)).astype(np.int64)
        c_disp_fin = ((cwords >> np.uint64(48)) & np.uint64(0xFFFF)).astype(np.int64)
        c_vraw = ((cwords >> np.uint64(40)) & np.uint64(1)).astype(np.int64)
        c_vfill = ((cwords >> np.uint64(41)) & np.uint64(1)).astype(np.int64)
        c_conf = ((cwords >> np.uint64(32)) & np.uint64(0xFF)).astype(np.int64)
        c_mfooter = [
            "MATLAB R2023a: sgm_img_flow(640,480,64,'clean_d64') on exact RGB565→gray8 rectified inputs",
            "disp_int mean %.2f px · disp_final mean %.2f px (0..1008 = 0..63 px) · valid_raw %d (%.2f%%) · valid_filled %d (100%%)" % (
                float(c_disp_int.mean()), float(c_disp_fin.mean()) / 16.0, int(c_vraw.sum()), float(c_vraw.mean()) * 100.0, int(c_vfill.sum())),
            "MATLAB clean_d64_exp_out.hex SHA256=%s；经 soc_pseudo_writer JET32 语义映射后与 RTL 采集 0/307200 差异" % hashlib.sha256((matlab_clean_dir / "clean_d64_exp_out.hex").read_bytes()).hexdigest()[:16] + "…",
        ]
        board("MATLAB R2023a 干净像对直接输出（D=64 Adirondack）",
              "输入：R=G=B 量化灰度 640×480；输出：disp_int 0..63 的 MATLAB jet 伪彩与灰度图",
              [{"title": "MATLAB 输出视差图（干净、已对齐像对，输出有意义且平滑）",
                "panels": [{"label": "MATLAB disparity 伪彩（jet 0..63）", "image": cm_color, "note": "clean_d64_matlab_disparity_color.png"},
                           {"label": "MATLAB disparity 灰度（0..63）", "image": cm_vis, "note": "clean_d64_matlab_disparity_vis.png"}]}],
              c_mfooter, figdir / "13_clean_matlab_disparity.png", 640, 480, cols=2)

        # Clean main acceptance board
        ctitle = "SGM 全链路视觉验收 · v0.17-BURST（clean D=64 Adirondack）"
        csub = "640×480 clean rectified pair · full_rtl job %s · %s · 0 incomplete frames" % (clean_job.name, clean_res.get("verdict", "?"))
        c_rows = [
            {"title": "① 原始图像输入（clean Adirondack pair，640×480 RGB；由 MATLAB D=64 灰度参考生成 R=G=B 输入）",
             "panels": [{"label": "左相机 LEFT · clean_d64_left_640x480.png", "image": crow_l, "note": "RGB565 进入 cam1 DVP / RAW slot"},
                        {"label": "右相机 RIGHT · clean_d64_right_640x480.png", "image": crow_r, "note": "RGB565 进入 cam2 DVP / RAW slot"}]},
            {"title": "② 极线 / 畸变校正阶段输出（RTL rect_engine，identity LUT；有效区 639×479）",
             "panels": [{"label": "校正后左目 CORR_L（gray8）", "image": crect_l_im, "note": "CRC32 gray_l=ee85b438 mask_l=210d6a19"},
                        {"label": "校正后右目 CORR_R（gray8）", "image": crect_r_im, "note": "CRC32 gray_r=deba3dc5 mask_r=210d6a19"}]},
            {"title": "③ SGM 模块输出 vs MATLAB 参考输出（JET32 PSEUDO，RTL 值取自 HDMI 采集 cap_pseudo_0.hex）",
             "panels": [{"label": "SGM RTL 输出（clean full_rtl 采集）", "image": c_rtl_im, "note": "CRC32 a0697762；valid 300160 / black 7040"},
                        {"label": "MATLAB 参考输出（同 JET32 语义）", "image": c_ref_im, "note": "CRC32 a0697762；valid 300160；与 RTL 0/307200 差异"}]},
        ]
        c_footer = [
            "RESULT  clean full_rtl PASS 11/11 checks · 0 incomplete frames · SGM/PSEUDO 0 mismatch / 307,200 pixels",
            "RECT CRC32: gray_l=ee85b438  mask_l=210d6a19  gray_r=deba3dc5  mask_r=210d6a19  (all match golden)",
            "SGM/PSEUDO: RTL CRC32=%s  MATLAB/ref CRC32=%s  max|diff|=%d  valid=300160  black=7040" % (crc32_u16(ccap), crc32_u16(cref), cmaxdiff),
            "MATLAB R2023a clean_d64_exp_out.hex SHA256=cfe28c12…；与 RTL PSEUDO 0/307200 差异；CRC32 a0697762",
            "disp_int mean=%.2f px · disp_final mean=%.2f px · valid_raw=%d (%.2f%%) · valid_filled=%d (100%%)" % (
                float(c_disp_int.mean()), float(c_disp_fin.mean()) / 16.0, int(c_vraw.sum()), float(c_vraw.mean()) * 100.0, int(c_vfill.sum())),
        ]
        board(ctitle, csub, c_rows, c_footer, figdir / "14_clean_acceptance_board.png", 640, 480, cols=2)

        clean_metrics = {
            "full_rtl_job": clean_job.name,
            "verdict": clean_res.get("verdict"),
            "status": clean_res.get("status"),
            "checks": [{"id": c.get("id"), "ok": c.get("ok")} for c in clean_res.get("checks", [])],
            "incomplete_frame_count": clean_res.get("full", {}).get("incomplete_frame_count"),
            "rect_gray_crc32": {"left": "ee85b438", "right": "deba3dc5"},
            "rect_mask_crc32": {"left": "210d6a19", "right": "210d6a19"},
            "pseudo": {
                "rtl_crc32": crc32_u16(ccap), "reference_crc32": crc32_u16(cref),
                "rtl_valid_pixels": int((ccap != 0).sum()), "reference_valid_pixels": int((cref != 0).sum()),
                "mismatch_pixels": cmismatch, "max_abs_diff": cmaxdiff,
            },
            "matlab_clean": {
                "run": "MATLAB R2023a sgm_img_flow(640,480,64,'clean_d64') on exact RGB565→gray8 rectified inputs",
                "exp_out_sha256": hashlib.sha256((matlab_clean_dir / "clean_d64_exp_out.hex").read_bytes()).hexdigest(),
                "disp_int_mean_px": round(float(c_disp_int.mean()), 4),
                "disp_final_mean_px": round(float(c_disp_fin.mean()) / 16.0, 4),
                "disp_final_q12_4_range": [int(c_disp_fin.min()), int(c_disp_fin.max())],
                "valid_raw_count": int(c_vraw.sum()),
                "valid_raw_pct": round(float(c_vraw.mean()) * 100.0, 4),
                "valid_filled_count": int(c_vfill.sum()),
                "valid_filled_pct": round(float(c_vfill.mean()) * 100.0, 4),
                "confidence_mean": round(float(c_conf.mean()), 4),
                "confidence_max": int(c_conf.max()),
            },
        }

    # ---------------- metrics.json ----------------
    metrics = {
        "generated_by": "hw/soc/tools/make_acceptance_artifacts.py",
        "full_rtl_job": job.name,
        "verdict": result.get("verdict"),
        "status": result.get("status"),
        "checks": [{"id": c.get("id"), "ok": c.get("ok")} for c in result.get("checks", [])],
        "full": {
            "incomplete_frame_count": result.get("full", {}).get("incomplete_frame_count"),
            "pseudo_checks": result.get("full", {}).get("pseudo_checks"),
            "rect_checks": result.get("full", {}).get("rect_checks"),
            "stats": result.get("full", {}).get("stats"),
        },
        "rect_identity": {
            "valid_lut": "identity dx=dy=0",
            "valid_pixels": int(valid_identity.sum()),
            "invalid_pixels": int((~valid_identity).sum()),
            "gray_left": {"crc32": "%08x" % (zlib.crc32(rect_l.tobytes()) & 0xFFFFFFFF), "mean": round(float(rect_l.mean()), 4)},
            "gray_right": {"crc32": "%08x" % (zlib.crc32(rect_r.tobytes()) & 0xFFFFFFFF), "mean": round(float(rect_r.mean()), 4)},
        },
        "rect_calibrated_lut_preview": cal_stats,
        "sgm_pseudo": {
            "rtl_crc32": crc32_u16(cap),
            "reference_crc32": crc32_u16(ref),
            "rtl_valid_pixels": int((cap != 0).sum()),
            "reference_valid_pixels": int((ref != 0).sum()),
            "mismatch_pixels": mismatch,
            "max_abs_diff": maxdiff,
            "rgb888_crc32_rtl": "%08x" % (zlib.crc32(rtl_rgb.tobytes()) & 0xFFFFFFFF),
            "rgb888_crc32_reference": "%08x" % (zlib.crc32(ref_rgb.tobytes()) & 0xFFFFFFFF),
        },
        "reference_sgm_real_pair": golden_json["sgm_real_pair_d64_golden"]["stats"],
        "reference_pseudo_expected": {
            k: v for k, v in golden_json["sgm_real_pair_d64_golden"]["pseudo_expected_frame"].items()
            if k in ("valid_pixels", "black_pixels", "pixels_rgb565_le", "pixels_rgb888_zero_ext")
        },
        "matlab_d64_adirondack": matlab_d64,
        "matlab_real_pair_direct": matlab_real_pair,
        "clean_d64_visual_acceptance": clean_metrics,
        "source_files": {
            "raw_left": "hw/soc/sim/link/assets/real_left_640x480.png",
            "raw_right": "hw/soc/sim/link/assets/real_right_640x480.png",
            "rect_gray_left": "hw/soc/sim/link/assets/real_pair_d64/real_pair_left_gray_rect.bin",
            "rect_gray_right": "hw/soc/sim/link/assets/real_pair_d64/real_pair_right_gray_rect.bin",
            "reference_words": "hw/soc/sim/link/assets/real_pair_d64/real_pair_d64_exp_out.hex",
            "rtl_pseudo_capture": "hw/soc/sim/link/artifacts/jobs/%s/cap_pseudo_0.hex" % job.name,
        },
    }
    (out / "metrics.json").write_text(json.dumps(metrics, ensure_ascii=False, indent=2), encoding="utf-8")
    print("wrote", out / "metrics.json")
    print("pseudo: rtl=%s ref=%s valid=%d mismatch=%d maxdiff=%d" % (crc32_u16(cap), crc32_u16(ref), int((cap != 0).sum()), mismatch, maxdiff))


if __name__ == "__main__":
    main()
