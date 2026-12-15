function small_flow()
% SMALL_FLOW  Small-config (32x12, D=32) golden reference + stimulus.
%
% Deterministic synthetic stereo gray pair with a known row-constant true
% disparity (scene texture shifted per row), then the complete golden flow:
%   gray pair -> 5x5 census -> Hamming cost -> 4-path SGM + WTA
%             -> winner-margin confidence -> parabolic Q12.4 sub-pixel
%             -> 2-round global 3x3 distance-weighted hole fill
%                + row-wise residual fallback (SPEC v0.3 2.5)
%             -> 64-bit packed output word (SPEC 2.7).
%
% Default backend config: CONF_THRESH=8, BACKEND_CFG=4'b0011
% (SUBPIXEL_EN=1, HOLE_FILL_EN=1, MEDIAN_EN=0, FILL_MODE=0 nearest residual),
% FILL_MAX_DIST=0.
%
% Outputs (in Verification_model/):
%   small_pix.hex, small_exp_out.hex
%   small_exp_disp_int.hex, small_exp_conf.hex, small_exp_disp_sub.hex,
%   small_exp_disp_final.hex, small_exp_valid_raw.hex,
%   small_exp_valid_filled.hex
%   small_reference.mat, small_backend_stats.txt, small_gt_row.txt

thisDir = fileparts(mfilename('fullpath'));
if isempty(thisDir), thisDir = pwd; end

%% ----------------------- configuration ---------------------------------
cfg.W        = 32;
cfg.H        = 12;
cfg.D        = 32;
cfg.CBITS    = 24;
cfg.P1       = 3;
cfg.P2       = 24;
cfg.INVALID  = 48;
% backend defaults (SPEC 2.8 / INTERFACES section 4)
cfg.conf_thresh   = 8;
cfg.backend_cfg   = 3;      % 4'b0011: SUBPIXEL_EN=1, HOLE_FILL_EN=1
cfg.fill_max_dist = 0;      % whole row
cfg.sub_frac_bits = 4;

%% ----------------------- deterministic synthetic stereo pair -----------
% Row-constant ground-truth disparity so the pair is geometrically exact:
%   scene : H x (W + D - 1) deterministic texture
%   left(c)  = scene(c)
%   right(c) = scene(c + gt(r))  -> left(c) matches right(c - gt(r))
% The outer 2 rows / 2 columns still give census = 0 in both images, which
% guarantees low-confidence / hole-filled pixels in the reference.
rng(20261214, 'twister');
gtRow = [4 6 8 10 12 14 16 18 20 22 24 26];   % 1 x H true disparity per row
assert(numel(gtRow) == cfg.H);
scene = uint8(randi([0 255], cfg.H, cfg.W + cfg.D - 1));

L = scene(:, 1:cfg.W);
R = zeros(cfg.H, cfg.W, 'uint8');
for r = 1:cfg.H
    R(r, :) = scene(r, gtRow(r) + (1:cfg.W));
end

%% ----------------------- golden flow -----------------------------------
Lc = census_5x5_ref(L, cfg.CBITS);
Rc = census_5x5_ref(R, cfg.CBITS);
C  = sgm_matching_cost_ref(Lc, Rc, cfg);
[dispMat, Ssum] = sgm_4path_ref(C, cfg);
res = sgm_backend_ref(Ssum, cfg);
if ~isequal(res.disp_int, dispMat)
    error('small_flow: backend disp_int differs from WTA result');
end
words = sgm_pack_ref(res);

fprintf('[MATLAB small flow] W=%d H=%d D=%d P1=%d P2=%d INVALID=%d\n', ...
    cfg.W, cfg.H, cfg.D, cfg.P1, cfg.P2, cfg.INVALID);
fprintf('[MATLAB small flow] disp_int range: %d..%d mean=%.3f\n', ...
    min(dispMat(:)), max(dispMat(:)), mean(double(dispMat(:))));

%% ----------------------- write stimulus / reference ---------------------
% Input beat: bits[7:0] = left gray, bits[15:8] = right gray
pix = uint16(L) + bitshift(uint16(R), 8);
write_hex_file(fullfile(thisDir,'small_pix.hex'), reshape(pix',1,[]), 16);
write_hex_file(fullfile(thisDir,'small_exp_out.hex'), reshape(words',1,[]), 64);
write_hex_file(fullfile(thisDir,'small_exp_disp_int.hex'), ...
    uint32(reshape(res.disp_int',1,[])), 16);
write_hex_file(fullfile(thisDir,'small_exp_conf.hex'), ...
    uint32(reshape(res.confidence',1,[])), 8);
write_hex_file(fullfile(thisDir,'small_exp_disp_sub.hex'), ...
    uint32(reshape(res.disp_sub',1,[])), 16);
write_hex_file(fullfile(thisDir,'small_exp_disp_final.hex'), ...
    uint32(reshape(res.disp_final',1,[])), 16);
write_hex_file(fullfile(thisDir,'small_exp_valid_raw.hex'), ...
    uint32(reshape(res.valid_raw',1,[])), 4);
write_hex_file(fullfile(thisDir,'small_exp_valid_filled.hex'), ...
    uint32(reshape(res.valid_filled',1,[])), 4);

%% ----------------------- statistics -------------------------------------
txt = backend_stats_text('small', res, cfg);
fid = fopen(fullfile(thisDir,'small_backend_stats.txt'), 'w');
fprintf(fid, '%s', txt);
fclose(fid);
fprintf('%s', txt);

fid = fopen(fullfile(thisDir,'small_gt_row.txt'), 'w');
fprintf(fid, 'row_1based true_disparity\n');
for r = 1:cfg.H
    fprintf(fid, '%d %d\n', r, gtRow(r));
end
fclose(fid);

save(fullfile(thisDir,'small_reference.mat'), ...
    'cfg','L','R','Lc','Rc','C','Ssum','dispMat','res','words','gtRow','-v7');
fprintf('[MATLAB small flow] %d pixels, outputs written to %s\n', ...
    cfg.W*cfg.H, thisDir);
fprintf('[MATLAB small flow] DONE\n');
end
