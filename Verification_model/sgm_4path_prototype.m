%% sgm_4path_prototype.m
% MATLAB algorithm prototype for the 4-path SGM PE (sgm_new_4).
%
% The prototype is written bit-exactly against the RTL behaviour:
%   * census transform is taken as already done -> 24-bit census inputs
%   * matching cost  : Hamming distance of census vectors
%   * left mask      : d > col -> cost = SGM_INVALID_COST (48)
%   * 4 path directions:
%         Lr0 : (r, c-1)      horizontal left  (register)
%         Lr1 : (r-1, c-1)    up-left          (RAM)
%         Lr2 : (r-1, c)      up               (RAM)
%         Lr3 : (r-1, c+1)    up-right         (RAM)
%   * boundary prev vector = all zeros  => Lr = C
%   * recurrence:
%         Lr(p,d) = C(p,d) + min( Lr(prev,d),
%                                 Lr(prev,d-1)+P1,
%                                 Lr(prev,d+1)+P1,
%                                 min_k Lr(prev,k)+P2 )
%                   - min_k Lr(prev,k)
%   * aggregate cost = Lr0 + Lr1 + Lr2 + Lr3
%   * WTA with smallest-d tie break
%
% It also synthesizes a stereo census test pattern with a known disparity
% map and writes the hex stimulus/reference files consumed by
% tb_sgm_new_4_algo.v.
%
% Output files:
%   test_l_census.hex   : left  census stream, one 24-bit word per pixel
%   test_r_census.hex   : right census stream, one 24-bit word per pixel
%   test_exp_disp.hex   : expected disparity, one word per pixel
%   test_pattern.mat    : complete pattern + reference maps
%
% usage: run in Verification_model folder or specify outDir.

clear; clc;

%% ----------------------- configuration -------------------------------
W      = 32;     % image width
H      = 12;     % image height
D      = 32;     % max disparity levels (0..D-1), matches MAX_MATCH_DEPTH
CBITS  = 24;     % census width
P1     = 3;
P2     = 24;
INVALID= 48;
outDir = fileparts(mfilename('fullpath'));
if isempty(outDir), outDir = pwd; end

%% ----------------------- synthetic stereo pattern ---------------------
rng(20260820,'twister');

% Ground-truth disparity is constant on each row so the synthetic stereo
% pair is geometrically exact:
%     left(c)  = S(c)
%     right(c) = S(c + gt_row)
% For candidate d = gt_row (valid when c >= d) the census cost is exactly 0.
[cc,rr] = meshgrid(0:W-1,0:H-1);
gt_raw = uint8(mod(2 + floor(rr/2), D));    % constant per row
gt = min(gt_raw, uint8(cc));                % informational left-mask clamp

% underlying scene census codes, length W + (D-1)
S = randi([0, 2^CBITS-1], H, W + D - 1, 'uint32');

L = zeros(H,W,'uint32');
R = zeros(H,W,'uint32');
for r = 1:H
    g = double(gt_raw(r,1));                % row-constant true disparity
    for c = 1:W
        L(r,c) = S(r, c);                   % left = scene at c
        R(r,c) = S(r, c + g);               % right = scene at c+g
    end
end

%% ----------------------- matching cost ---------------------------------
% cost(r,c,d+1)
C = zeros(H,W,D,'uint16');
for d = 1:D
    for r = 1:H
        for c = 1:W
            if c >= d          % 1-based: equivalent to 0-based c-1 >= d-1
                x = bitxor(L(r,c), R(r,c-d+1));
                C(r,c,d) = uint16(sum(bitget(x, 1:CBITS)));
            else
                C(r,c,d) = uint16(INVALID);
            end
        end
    end
end

%% ----------------------- 4-path SGM aggregation ------------------------
% per-direction path cost buffers, dimensions (path,r,c,d)
Lr = zeros(4,H,W,D,'double');
for r = 1:H
    for c = 1:W
        for d = 1:D
            % ---- Lr0 : (r, c-1) ----
            if c == 1
                Lr(1,r,c,d) = double(C(r,c,d));
            else
                Lr(1,r,c,d) = double(C(r,c,d)) + smg_transition(squeeze(Lr(1,r,c-1,:)), d, P1, P2, INVALID);
            end

            % ---- Lr1 : (r-1, c-1) ----
            if r == 1 || c == 1
                Lr(2,r,c,d) = double(C(r,c,d));
            else
                Lr(2,r,c,d) = double(C(r,c,d)) + smg_transition(squeeze(Lr(2,r-1,c-1,:)), d, P1, P2, INVALID);
            end

            % ---- Lr2 : (r-1, c) ----
            if r == 1
                Lr(3,r,c,d) = double(C(r,c,d));
            else
                Lr(3,r,c,d) = double(C(r,c,d)) + smg_transition(squeeze(Lr(3,r-1,c,:)), d, P1, P2, INVALID);
            end

            % ---- Lr3 : (r-1, c+1) ----
            if r == 1 || c == W
                Lr(4,r,c,d) = double(C(r,c,d));
            else
                Lr(4,r,c,d) = double(C(r,c,d)) + smg_transition(squeeze(Lr(4,r-1,c+1,:)), d, P1, P2, INVALID);
            end
        end
    end
end

Ssum = squeeze(sum(Lr,1));   % H x W x D aggregate cost

%% ----------------------- WTA -------------------------------------------
[~,dispMat] = min(Ssum,[],3);          % smallest d wins ties
dispMat = dispMat - 1;                 % 0-based disparity

%% ----------------------- quality statistics ----------------------------
gtMat = double(gt);
bad = dispMat ~= gtMat;
error_rate = 100 * sum(bad(:)) / numel(gtMat);
mean_abs_err = mean(abs(dispMat(:) - gtMat(:)));
fprintf('[MATLAB prototype] W=%d H=%d D=%d P1=%d P2=%d\n',W,H,D,P1,P2);
fprintf('[MATLAB prototype] exact-match=%.2f%%  error-rate=%.4f%%  MAE=%.4f\n', ...
        100-error_rate, error_rate, mean_abs_err);

%% ----------------------- write stimulus / reference ---------------------
% RTL streams are row-major (raster order); MATLAB matrices are column-major,
% so transpose before flattening.
write_hex_file(fullfile(outDir,'test_l_census.hex'), reshape(L',1,[]),  CBITS);
write_hex_file(fullfile(outDir,'test_r_census.hex'), reshape(R',1,[]),  CBITS);
write_hex_file(fullfile(outDir,'test_exp_disp.hex'), uint32(reshape(dispMat',1,[])), 16);

save(fullfile(outDir,'test_pattern.mat'),'W','H','D','CBITS','P1','P2','INVALID', ...
     'gt','L','R','C','Lr','Ssum','dispMat');

fprintf('[MATLAB prototype] stimulus/reference files written to %s\n', outDir);

%% ----------------------- local functions --------------------------------
function y = smg_transition(prev, d, P1, P2, INVALID)
    % prev : D x 1 vector, 1-based d
    D = numel(prev);
    minprev = min(prev);
    y = prev(d) - minprev;
    if d > 1
        y = min(y, prev(d-1) - minprev + P1);
    else
        y = min(y, INVALID);
    end
    if d < D
        y = min(y, prev(d+1) - minprev + P1);
    else
        y = min(y, INVALID);
    end
    y = min(y, minprev + P2 - minprev);  % == P2
    y = max(y, 0);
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
