%% sgm_img_flow.m
% MATLAB reference / stimulus generator for the real-image DUT run.
%
% Flow:
%   1. Read the source stereo gray pair from test_img/gray
%      (left_gray_resize.png / right_gray_resize.png, already adapted to
%      the DUT default frame 640x480; original names are used as fallback).
%   2. Use the image at its native size when it already matches the DUT
%      frame; otherwise resize to the requested W x H with bilinear
%      interpolation.
%   3. Build the 24-bit 5x5 census streams exactly in the RTL bit order
%      (bit23 = window p11 ... bit0 = window p55; centre p33 excluded).
%      Pixels in the outer 2 rows / 2 columns are forced to census = 0,
%      matching the boundary behaviour of RTL census_5x5.
%   4. Run the 4-path SGM reference (P1=3, P2=24, D=32, invalid cost 48,
%      smallest-d tie break) - same recurrence as sgm_new_4 with its
%      default MAX_MATCH_DEPTH_WIDTH=5.
%   5. Write census stimulus hex + expected disparity hex for ModelSim,
%      and save the MATLAB disparity result images into test_img/disparity.
%   6. Run the integer backend reference (sgm_backend_ref): winner-margin
%      confidence, parabolic Q12.4 sub-pixel, 2-round global 3x3
%      distance-weighted hole fill + row-wise residual fallback, and
%      64-bit word packing (SPEC v0.3 2.3-2.7, default config: CONF_THRESH=8,
%      BACKEND_CFG=4'b0011, FILL_MAX_DIST=0), and write the new-format
%      reference vectors consumed by the AXI/SV regression.
%
% Outputs:
%   Verification_model/img_l_census.hex, img_r_census.hex, img_exp_disp.hex
%   Verification_model/img_pix.hex, img_exp_out.hex,
%                      img_exp_disp_int/conf/disp_sub/disp_final/
%                      valid_raw/valid_filled.hex,
%                      img_backend_stats.txt, img_reference.mat
%   test_img/disparity/matlab_disparity_raw.png / matlab_disparity_vis.png

function sgm_img_flow(argW, argH, argD, argPrefix)
% sgm_img_flow([W H D PREFIX]) - optional args for a fast sanity run.
% PREFIX defaults to 'img' and selects the output filename prefix, e.g.
%   sgm_img_flow(640, 480, 128, 'img_d128')
% writes img_d128_pix.hex, img_d128_exp_out.hex, ... without touching the
% default D=32 img_* vectors.
if nargin < 3
    cfg.D = 32;     % DUT default: 2^5 = 32 disparity levels
else
    cfg.D = argD;
end
if nargin < 2
    cfg.H = 480;    % DUT default frame height
else
    cfg.H = argH;
end
if nargin < 1
    cfg.W = 640;    % DUT default frame width
else
    cfg.W = argW;
end
if nargin < 4 || isempty(argPrefix)
    prefix = 'img';
else
    prefix = argPrefix;
end
if ~ischar(prefix)
    error('sgm_img_flow: prefix argument must be a char vector');
end

%% ----------------------- configuration ---------------------------------
cfg.CBITS    = 24;
cfg.P1       = 3;
cfg.P2       = 24;
cfg.INVALID  = 48;
% backend defaults (SPEC 2.8 / INTERFACES section 4)
cfg.conf_thresh   = 8;
cfg.backend_cfg   = 3;      % 4'b0011: SUBPIXEL_EN=1, HOLE_FILL_EN=1
cfg.fill_max_dist = 0;      % whole row
cfg.sub_frac_bits = 4;

%% ----------------------- directories -----------------------------------
% Resolve every directory relative to this file so the flow runs from any
% working directory and on any machine (no absolute paths are stored).
thisDir = fileparts(mfilename('fullpath'));   % .../Verification_model
rootDir = fileparts(thisDir);                 % repository root

srcDir  = fullfile(rootDir, 'test_img', 'gray');
workDir = thisDir;
outDir  = fullfile(rootDir, 'test_img', 'disparity');

if ~exist(workDir,'dir'), mkdir(workDir); end
if ~exist(outDir,'dir'),  mkdir(outDir);  end

%% ----------------------- read source pair ------------------------------
leftFile = fullfile(srcDir,'left_gray_resize.png');
rightFile = fullfile(srcDir,'right_gray_resize.png');
if ~exist(leftFile,'file'), leftFile = fullfile(srcDir,'left_gray.png'); end
if ~exist(rightFile,'file'), rightFile = fullfile(srcDir,'right_gray.png'); end

Lf = imread(leftFile);
Rf = imread(rightFile);
if ndims(Lf) == 3, Lf = rgb2gray(Lf); end
if ndims(Rf) == 3, Rf = rgb2gray(Rf); end
Lf = im2uint8(Lf);
Rf = im2uint8(Rf);

if size(Lf,1) == cfg.H && size(Lf,2) == cfg.W
    L = Lf;   % input already adapted to the DUT frame
    R = Rf;
    fprintf('[MATLAB image flow] input already at DUT frame size\n');
else
    L = imresize(Lf, [cfg.H cfg.W], 'bilinear');
    R = imresize(Rf, [cfg.H cfg.W], 'bilinear');
end

imwrite(L, fullfile(workDir,[prefix '_left_q.png']));
imwrite(R, fullfile(workDir,[prefix '_right_q.png']));

fprintf('[MATLAB image flow] source      : %s (%dx%d)\n', srcDir, size(Lf,2), size(Lf,1));
fprintf('[MATLAB image flow] DUT frame   : %dx%d, D=%d, P1=%d, P2=%d\n', ...
        cfg.W, cfg.H, cfg.D, cfg.P1, cfg.P2);

%% ----------------------- 5x5 census transform ---------------------------
Lc = census_5x5_ref(L, cfg.CBITS);
Rc = census_5x5_ref(R, cfg.CBITS);

write_hex_file(fullfile(workDir,[prefix '_l_census.hex']), uint32(reshape(Lc',1,[])), cfg.CBITS);
write_hex_file(fullfile(workDir,[prefix '_r_census.hex']), uint32(reshape(Rc',1,[])), cfg.CBITS);
fprintf('[MATLAB image flow] census stimulus written (%d words per camera)\n', cfg.W*cfg.H);

%% ----------------------- raw gray pair stimulus (AXI input beat) --------
% bits[7:0] = left gray, bits[15:8] = right gray
pix = uint16(L) + bitshift(uint16(R), 8);
write_hex_file(fullfile(workDir,[prefix '_pix.hex']), reshape(pix',1,[]), 16);

%% ----------------------- matching cost ----------------------------------
C = sgm_matching_cost_ref(Lc, Rc, cfg);

%% ----------------------- 4-path SGM aggregation + WTA -------------------
[dispMat, Ssum] = sgm_4path_ref(C, cfg);
fprintf('[MATLAB image flow] disparity range : %d .. %d, mean=%.3f\n', ...
        min(dispMat(:)), max(dispMat(:)), mean(dispMat(:)));

%% ----------------------- MATLAB result images ----------------------------
raw16 = uint16(dispMat);
if strcmp(prefix, 'img')
    pngBase = 'matlab_disparity';
else
    pngBase = [prefix '_matlab_disparity'];
end
imwrite(raw16, fullfile(outDir,[pngBase '_raw.png']));

vis = uint8(255 * double(dispMat) / double(cfg.D - 1));
imwrite(vis, fullfile(outDir,[pngBase '_vis.png']));

% also save a jet-colour visualisation for the report / vision toolkit
rgb = ind2rgb(vis + 1, jet(256));
imwrite(rgb, fullfile(outDir,[pngBase '_color.png']));

%% ----------------------- expected disparity hex --------------------------
write_hex_file(fullfile(workDir,[prefix '_exp_disp.hex']), uint32(reshape(dispMat',1,[])), 16);

%% ----------------------- integer backend reference ----------------------
res = sgm_backend_ref(Ssum, cfg);
if ~isequal(res.disp_int, dispMat)
    error('sgm_img_flow: backend disp_int differs from WTA result');
end
words = sgm_pack_ref(res);

write_hex_file(fullfile(workDir,[prefix '_exp_out.hex']), reshape(words',1,[]), 64);
write_hex_file(fullfile(workDir,[prefix '_exp_disp_int.hex']), ...
    uint32(reshape(res.disp_int',1,[])), 16);
write_hex_file(fullfile(workDir,[prefix '_exp_conf.hex']), ...
    uint32(reshape(res.confidence',1,[])), 8);
write_hex_file(fullfile(workDir,[prefix '_exp_disp_sub.hex']), ...
    uint32(reshape(res.disp_sub',1,[])), 16);
write_hex_file(fullfile(workDir,[prefix '_exp_disp_final.hex']), ...
    uint32(reshape(res.disp_final',1,[])), 16);
write_hex_file(fullfile(workDir,[prefix '_exp_valid_raw.hex']), ...
    uint32(reshape(res.valid_raw',1,[])), 4);
write_hex_file(fullfile(workDir,[prefix '_exp_valid_filled.hex']), ...
    uint32(reshape(res.valid_filled',1,[])), 4);

txt = backend_stats_text(prefix, res, cfg);
fid = fopen(fullfile(workDir,[prefix '_backend_stats.txt']), 'w');
fprintf(fid, '%s', txt);
fclose(fid);
fprintf('%s', txt);

save(fullfile(workDir,[prefix '_reference.mat']), ...
    'cfg','L','R','Lc','Rc','C','Ssum','dispMat','res','words','-v7.3');

fprintf('[MATLAB image flow] outputs written to %s\n', outDir);
fprintf('[MATLAB image flow] DONE\n');
end
