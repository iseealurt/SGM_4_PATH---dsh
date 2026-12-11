%% sgm_img_export.m
% Read the DUT disparity hex dumped by tb_sgm_new_4_img, convert it to the
% same image formats as the MATLAB reference, and compute comparison metrics.
%
% Outputs (test_img/disparity):
%   dut_disparity_raw.png    : exact 16-bit disparity from the DUT
%   dut_disparity_vis.png    : 8-bit gray visualization (0..D-1 -> 0..255)
%   dut_disparity_color.png  : jet visualization
%   disparity_diff_heatmap.png
%   comparison_metrics.txt

% Resolve directories relative to this file, so no absolute path is needed.
thisDir = fileparts(mfilename('fullpath'));   % .../Verification_model
rootDir = fileparts(thisDir);                 % repository root

workDir = thisDir;
outDir  = fullfile(rootDir, 'test_img', 'disparity');

S = load(fullfile(workDir,'img_reference.mat'));
cfg = S.cfg; dispMat = S.dispMat;   % MATLAB reference, H x W
W = cfg.W; H = cfg.H; D = cfg.D;

%% read DUT hex (ModelSim $writememh has '//' header lines)
got = read_writememh_hex(fullfile(workDir,'img_got_disp.hex'));
if numel(got) ~= W*H
    error('got hex has %d words, expected %d', numel(got), W*H);
end
got = uint16(reshape(got, W, H).');   % file is row-major -> H x W

%% numerical comparison
diffMap = abs(double(got) - double(dispMat));
mismatch = sum(got(:) ~= dispMat(:));
nPix = numel(got);
mismatchRate = 100 * mismatch / nPix;
mae = mean(diffMap(:));
rms = sqrt(mean(diffMap(:).^2));
maxerr = max(diffMap(:));
badIdx = find(got(:) ~= dispMat(:));

fprintf('DUT vs MATLAB  : W=%d H=%d D=%d\n', W, H, D);
fprintf('  pixels          : %d\n', nPix);
fprintf('  mismatches      : %d\n', mismatch);
fprintf('  mismatch rate   : %.6f %%\n', mismatchRate);
fprintf('  MAE             : %.6f\n', mae);
fprintf('  RMS error       : %.6f\n', rms);
fprintf('  max abs error   : %d\n', maxerr);
for k = 1:min(5,numel(badIdx))
    idx = badIdx(k);
    r0 = floor((idx-1)/W); c0 = mod(idx-1, W);
    fprintf('  first mismatches: r=%d c=%d got=%d exp=%d\n', r0, c0, got(idx), dispMat(idx));
end

%% images
imwrite(got, fullfile(outDir,'dut_disparity_raw.png'));

visGot = uint8(255 * double(got) / double(D - 1));
imwrite(visGot, fullfile(outDir,'dut_disparity_vis.png'));
imwrite(ind2rgb(visGot + 1, jet(256)), fullfile(outDir,'dut_disparity_color.png'));

visDiff = uint8(min(255, diffMap * 8));
imwrite(visDiff, fullfile(outDir,'disparity_diff_heatmap.png'));
imwrite(ind2rgb(visDiff + 1, jet(256)), fullfile(outDir,'disparity_diff_color.png'));

%% metrics file
fid = fopen(fullfile(outDir,'comparison_metrics.txt'),'w');
fprintf(fid, 'DUT vs MATLAB comparison metrics\n');
fprintf(fid, 'frame=%dx%d disparity_levels=%d P1=%d P2=%d invalid_cost=%d\n', ...
        W, H, D, cfg.P1, cfg.P2, cfg.INVALID);
fprintf(fid, 'pixels=%d\n', nPix);
fprintf(fid, 'mismatching_pixels=%d\n', mismatch);
fprintf(fid, 'mismatch_rate_percent=%.6f\n', mismatchRate);
fprintf(fid, 'mae=%.6f\n', mae);
fprintf(fid, 'rms_error=%.6f\n', rms);
fprintf(fid, 'max_abs_error=%d\n', maxerr);
fprintf(fid, 'bit_exact_pixels=%d\n', nPix - mismatch);
fclose(fid);

fprintf('outputs written to %s\n', outDir);

%% local functions
function v = read_writememh_hex(fname)
    fid = fopen(fname,'r');
    if fid < 0, error('cannot open %s', fname); end
    data = textscan(fid, '%s', 'CommentStyle', '//');
    fclose(fid);
    tokens = data{1};
    v = uint16(hex2dec(tokens));
end
