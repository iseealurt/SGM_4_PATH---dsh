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
%
% Outputs:
%   Verification_model/img_l_census.hex, img_r_census.hex, img_exp_disp.hex
%   Verification_model/img_reference.mat
%   test_img/disparity/matlab_disparity_raw.png / matlab_disparity_vis.png

function sgm_img_flow(argW, argH, argD)
% sgm_img_flow([W H D]) - optional args for a fast sanity run.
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

%% ----------------------- configuration ---------------------------------
cfg.CBITS    = 24;
cfg.P1       = 3;
cfg.P2       = 24;
cfg.INVALID  = 48;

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

imwrite(L, fullfile(workDir,'img_left_q.png'));
imwrite(R, fullfile(workDir,'img_right_q.png'));

fprintf('[MATLAB image flow] source      : %s (%dx%d)\n', srcDir, size(Lf,2), size(Lf,1));
fprintf('[MATLAB image flow] DUT frame   : %dx%d, D=%d, P1=%d, P2=%d\n', ...
        cfg.W, cfg.H, cfg.D, cfg.P1, cfg.P2);

%% ----------------------- 5x5 census transform ---------------------------
Lc = census_5x5_ref(L, cfg.CBITS);
Rc = census_5x5_ref(R, cfg.CBITS);

write_hex_file(fullfile(workDir,'img_l_census.hex'), uint32(reshape(Lc',1,[])), cfg.CBITS);
write_hex_file(fullfile(workDir,'img_r_census.hex'), uint32(reshape(Rc',1,[])), cfg.CBITS);
fprintf('[MATLAB image flow] census stimulus written (%d words per camera)\n', cfg.W*cfg.H);

%% ----------------------- matching cost ----------------------------------
C = matching_cost(Lc, Rc, cfg);

%% ----------------------- 4-path SGM aggregation + WTA -------------------
[dispMat, Ssum] = sgm_4path_ref(C, cfg);
fprintf('[MATLAB image flow] disparity range : %d .. %d, mean=%.3f\n', ...
        min(dispMat(:)), max(dispMat(:)), mean(dispMat(:)));

%% ----------------------- MATLAB result images ----------------------------
raw16 = uint16(dispMat);
imwrite(raw16, fullfile(outDir,'matlab_disparity_raw.png'));

vis = uint8(255 * double(dispMat) / double(cfg.D - 1));
imwrite(vis, fullfile(outDir,'matlab_disparity_vis.png'));

% also save a jet-colour visualisation for the report / vision toolkit
rgb = ind2rgb(vis + 1, jet(256));
imwrite(rgb, fullfile(outDir,'matlab_disparity_color.png'));

%% ----------------------- expected disparity hex --------------------------
write_hex_file(fullfile(workDir,'img_exp_disp.hex'), uint32(reshape(dispMat',1,[])), 16);

save(fullfile(workDir,'img_reference.mat'), 'cfg','L','R','Lc','Rc','C','Ssum','dispMat','-v7.3');

fprintf('[MATLAB image flow] outputs written to %s\n', outDir);
fprintf('[MATLAB image flow] DONE\n');
end

%% ----------------------- local functions ---------------------------------
function C = census_5x5_ref(img, CBITS)
    % 5x5 census, bit order identical to RTL census_5x5.
    [H,W] = size(img);
    P = zeros(H+4, W+4, 'uint8');
    P(3:H+2, 3:W+2) = img;

    C = zeros(H,W,'uint32');
    bitPos = CBITS - 1;   % MSB first: bit23 -> p11 ... bit0 -> p55
    for dr = -2:2
        for dc = -2:2
            if dr == 0 && dc == 0
                continue;   % centre pixel is excluded
            end
            N = P((1:H)+2+dr, (1:W)+2+dc);   % neighbour window
            C = bitor(C, bitshift(uint32(N > img), bitPos));
            bitPos = bitPos - 1;
        end
    end

    % RTL census_5x5 marks the outer 2 rows / 2 columns as boundary -> 0
    C([1 2 H-1 H], :) = 0;
    C(:, [1 2 W-1 W]) = 0;
end

function C = matching_cost(Lc, Rc, cfg)
    % Hamming cost on 24-bit census + left-mask invalid cost.
    H = cfg.H; W = cfg.W; D = cfg.D; INVALID = cfg.INVALID;
    C = zeros(H, W, D, 'uint16');

    pc8 = uint16(sum(dec2bin(0:255, 8) - '0', 2));   % popcount LUT

    for d = 1:D
        x = zeros(H, W, 'uint32');
        if d <= W
            x(:, d:end) = bitxor(uint32(Lc(:, d:end)), uint32(Rc(:, 1:W-d+1)));
        end

        pop = pc8(bitand(x, uint32(255)) + 1) ...
            + pc8(bitand(bitshift(x, -8),  uint32(255)) + 1) ...
            + pc8(bitand(bitshift(x, -16), uint32(255)) + 1);

        cost = uint16(pop);
        invalid = repmat(uint16(INVALID), H, W);
        valid = repmat((0:W-1) >= (d-1), H, 1);   % left mask: col0 >= d0
        cost(~valid) = invalid(~valid);
        C(:,:,d) = cost;
    end
end

function [dispMat, Ssum] = sgm_4path_ref(C, cfg)
    % Bit-exact MATLAB prototype of the sgm_new_4 recurrence.
    % Lr(p,d) = C(p,d) + min(Lr(prev,d),
    %                         Lr(prev,d-1)+P1,
    %                         Lr(prev,d+1)+P1,
    %                         min_k Lr(prev,k)+P2)
    %           - min_k Lr(prev,k)
    % Boundary previous vector = all zeros (Lr = C).
    H = cfg.H; W = cfg.W; D = cfg.D;
    P1 = cfg.P1; P2 = cfg.P2; INVALID = cfg.INVALID;

    Ssum = zeros(H, W, D, 'uint32');

    % ---------- Lr0 : horizontal left (register path) ---------------------
    Lr0prev = zeros(1, D);
    for r = 1:H
        Crow = double(squeeze(C(r,:,:)));           % W x D
        for c = 1:W
            if c == 1
                prev = zeros(1, D);
            else
                prev = Lr0prev;
            end
            curr = Crow(c,:) + transition_vec(prev, P1, P2, INVALID);
            Lr0prev = curr;
            Ssum(r,c,:) = Ssum(r,c,:) + reshape(uint32(curr), [1 1 D]);
        end
    end

    % ---------- Lr1 : up-left diagonal (RAM path) --------------------------
    prevrow = zeros(W, D);
    for r = 1:H
        Crow = double(squeeze(C(r,:,:)));
        if r == 1
            curr = Crow;                            % prev vector = 0
        else
            prev = [zeros(1, D); prevrow(1:end-1, :)];   % (r-1,c-1), c=1 -> 0
            curr = Crow + transition_mat(prev, P1, P2, INVALID);
        end
        prevrow = curr;
        Ssum(r,:,:) = Ssum(r,:,:) + uint32(reshape(curr, [1 W D]));
    end

    % ---------- Lr2 : vertical up (RAM path) -------------------------------
    prevrow = zeros(W, D);
    for r = 1:H
        Crow = double(squeeze(C(r,:,:)));
        if r == 1
            curr = Crow;                            % prev vector = 0
        else
            curr = Crow + transition_mat(prevrow, P1, P2, INVALID);
        end
        prevrow = curr;
        Ssum(r,:,:) = Ssum(r,:,:) + uint32(reshape(curr, [1 W D]));
    end

    % ---------- Lr3 : up-right diagonal (RAM path) -------------------------
    prevrow = zeros(W, D);
    for r = 1:H
        Crow = double(squeeze(C(r,:,:)));
        if r == 1
            curr = Crow;                            % prev vector = 0
        else
            prev = [prevrow(2:end, :); zeros(1, D)];     % (r-1,c+1), c=W -> 0
            curr = Crow + transition_mat(prev, P1, P2, INVALID);
        end
        prevrow = curr;
        Ssum(r,:,:) = Ssum(r,:,:) + uint32(reshape(curr, [1 W D]));
    end

    % ---------- WTA, smallest-d tie break ---------------------------------
    [~, dispMat] = min(Ssum, [], 3);
    dispMat = uint16(dispMat - 1);
end

function T = transition_vec(prev, P1, P2, INVALID)
    % prev : 1 x D vector, 1-based d. Returns 1 x D.
    D = numel(prev);
    minprev = min(prev);
    T = prev - minprev;
    T = min(T, [INVALID, prev(1:end-1) - minprev + P1]);   % d-1 candidate
    T = min(T, [prev(2:end) - minprev + P1, INVALID]);     % d+1 candidate
    T = min(T, P2);
    T = max(T, 0);
end

function T = transition_mat(prev, P1, P2, INVALID)
    % prev : W x D matrix, one D-vector per pixel. Returns W x D.
    [W, D] = size(prev);
    minprev = min(prev, [], 2);
    T = prev - minprev;
    T = min(T, [INVALID*ones(W,1), prev(:,1:end-1) - minprev + P1]);
    T = min(T, [prev(:,2:end) - minprev + P1, INVALID*ones(W,1)]);
    T = min(T, P2);
    T = max(T, 0);
end

function write_hex_file(fname, data, bits)
    fid = fopen(fname,'w');
    if fid < 0
        error('cannot open %s', fname);
    end
    nhex = ceil(bits/4);
    for k = 1:numel(data)
        fprintf(fid, '%0*X\n', nhex, data(k));
    end
    fclose(fid);
end
