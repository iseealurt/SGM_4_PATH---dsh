function verify_vectors()
% VERIFY_VECTORS  Independent self-check of the golden vectors.
%
% Run after small_flow and sgm_img_flow(640,480,32).  Checks:
%   * every hex file: line count = W*H, exact hex width, LF line ends
%   * 64-bit packed words: field-by-field unpack == stage files, reserved
%     bits [47:42] == 0, and an independently repacked word == out file
%   * independent re-derivation of the backend (sort-based WTA/second
%     minimum, scalar Q12.4 parabola, scalar 2-round global synchronous
%     3x3 distance-weighted hole fill + cummax/cummin residual row
%     fallback, optional median) from the saved Ssum: all stages must
%     match the hex files with 0 mismatches
%   * small config: a completely independent scalar implementation of
%     census -> cost -> 4-path SGM -> WTA -> backend starts from
%     small_pix.hex and must match all 4 stage files with 0 mismatches
%   * img_pix.hex left/right bytes == test_img/gray PNGs, census spot
%     checks, img_exp_disp_int == legacy img_exp_disp
%   * backend variants (subpixel/fill/linear-residual/median/fill_max_dist)
%     on the small configuration against the independent model
%
% Writes Verification_model/backend_stats.md and prints PASS/FAIL.

thisDir = fileparts(mfilename('fullpath'));
if isempty(thisDir), thisDir = pwd; end
rootDir = fileparts(thisDir);

report = {};
problems = {};

add('# Golden-vector self-check / backend statistics');
add('');
add('- MATLAB: %s', version);
add('- Generated: %s', datestr(now, 31));
add('- Reproduce with: `cd Verification_model; small_flow; sgm_img_flow(640,480,32); verify_vectors`');
add('- Config: CONF_THRESH=8, BACKEND_CFG=4''b0011 (SUBPIX=1, HOLE_FILL=1, MEDIAN=0, FILL_MODE=0), FILL_MAX_DIST=0, SUB_FRAC_BITS=4, FILL_PASSES=2');
add('- Hole fill (SPEC v0.3 2.5): 2 global synchronous 3x3 rounds (weights orthogonal=2, diagonal=1) + row-wise residual fallback');
add('');

%% ======================================================================
%% Small configuration: 32x12, D=32
%% ======================================================================
Ws = 32; Hs = 12; Ds = 32;
Ns = Ws*Hs;
cfgSmall = struct('W',Ws,'H',Hs,'D',Ds,'CBITS',24,'P1',3,'P2',24,'INVALID',48, ...
    'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);

% -------- read all small files (format checked while reading) -----------
[pixS, ok] = read_hex_checked(fullfile(thisDir,'small_pix.hex'), 16, Ns);
if ~ok, fail('small_pix.hex format'); end
[outS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_out.hex'), 64, Ns);
if ~ok, fail('small_exp_out.hex format'); end
[diS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_disp_int.hex'), 16, Ns);
if ~ok, fail('small_exp_disp_int.hex format'); end
[coS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_conf.hex'), 8, Ns);
if ~ok, fail('small_exp_conf.hex format'); end
[dsS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_disp_sub.hex'), 16, Ns);
if ~ok, fail('small_exp_disp_sub.hex format'); end
[dfS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_disp_final.hex'), 16, Ns);
if ~ok, fail('small_exp_disp_final.hex format'); end
[vrS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_valid_raw.hex'), 4, Ns);
if ~ok, fail('small_exp_valid_raw.hex format'); end
[vfS, ok] = read_hex_checked(fullfile(thisDir,'small_exp_valid_filled.hex'), 4, Ns);
if ~ok, fail('small_exp_valid_filled.hex format'); end

% -------- independent scalar full pipeline from small_pix.hex -----------
Lg = reshape(uint8(bitand(pixS, uint32(255))), Ws, Hs).';
Rg = reshape(uint8(bitshift(pixS, -8)), Ws, Hs).';
LcI = indep_census(Lg);
RcI = indep_census(Rg);
CI  = indep_cost(LcI, RcI, Hs, Ws, Ds, 48);
[SSI, diI] = indep_sgm(CI, Hs, Ws, Ds, 3, 24);
resSI = indep_backend(SSI, cfgSmall);

smallMatch = struct();
% (file order is row-major: transpose the HxW matrices before comparing)
smallMatch.disp_int     = mism(diI.', diS);
smallMatch.confidence   = mism(resSI.confidence.', coS);
smallMatch.disp_sub     = mism(resSI.disp_sub.', dsS);
smallMatch.disp_final   = mism(resSI.disp_final.', dfS);
smallMatch.valid_raw    = mism(resSI.valid_raw.', vrS);
smallMatch.valid_filled = mism(resSI.valid_filled.', vfS);
smallMatch.packed_repack = mism(indep_pack(diS,dsS,coS,vrS,vfS,dfS), outS);
[smallMatch.packed_unpack, rsvS] = indep_unpack_check(outS, diS, dsS, coS, vrS, vfS, dfS);
if any(cell2mat(struct2cell(smallMatch)) ~= 0) || rsvS ~= 0
    fail('small: independent pipeline mismatches %s', ...
        mat2str(cell2mat(struct2cell(smallMatch))));
end

% compare saved small_reference.mat front-end results with independent ones
ms = load(fullfile(thisDir,'small_reference.mat'), 'Lc','Rc','C','Ssum','dispMat');
frontS = [mism(ms.Lc, LcI), mism(ms.Rc, RcI), ...
          mism(double(ms.C), double(CI)), mism(double(ms.Ssum), SSI), ...
          mism(double(ms.dispMat), diI)];
if any(frontS ~= 0)
    fail('small: front-end (Lc/Rc/C/Ssum/disp) mismatches vs independent = %s', mat2str(frontS));
end

% -------- backend variant tests (small) ---------------------------------
variantNames = {'0000_no-backend','0001_subpix-only','0010_fill-only-nearest', ...
    '1011_linear-residual','0011_fill_max_dist=2','0111_median-nearest', ...
    '1111_linear-residual+median','1011_linear-residual+fill_max_dist=2', ...
    '0011_fill_max_dist=1'};
variantCfg = [0, 1, 2, 11, 3, 7, 15, 11, 3];
variantFmd = [0, 0, 0, 0, 2, 0, 0, 2, 1];
variantMismatch = zeros(1, numel(variantCfg));
for v = 1:numel(variantCfg)
    cv = cfgSmall;
    cv.backend_cfg = variantCfg(v);
    cv.fill_max_dist = variantFmd(v);
    rv = sgm_backend_ref(ms.Ssum, cv);
    ri = indep_backend(ms.Ssum, cv);
    if bitand(cv.backend_cfg,4) ~= 0
        ri = indep_median3x3(ri);
    end
    variantMismatch(v) = mism(double(rv.disp_int), double(ri.disp_int)) + ...
        mism(double(rv.confidence), double(ri.confidence)) + ...
        mism(double(rv.valid_raw), double(ri.valid_raw)) + ...
        mism(double(rv.disp_sub), double(ri.disp_sub)) + ...
        mism(double(rv.disp_final), double(ri.disp_final)) + ...
        mism(double(rv.valid_filled), double(ri.valid_filled)) + ...
        mism(double(rv.valid_after_passes), double(ri.valid_after_passes));
end
if any(variantMismatch ~= 0)
    fail('small: backend variant mismatches = %s', mat2str(variantMismatch));
end

%% ======================================================================
%% Real image: 640x480, D=32
%% ======================================================================
Wi = 640; Hi = 480; Di = 32;
Ni = Wi*Hi;
cfgImg = struct('W',Wi,'H',Hi,'D',Di,'CBITS',24,'P1',3,'P2',24,'INVALID',48, ...
    'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);

[pixI, ok] = read_hex_checked(fullfile(thisDir,'img_pix.hex'), 16, Ni);
if ~ok, fail('img_pix.hex format'); end
[outI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_out.hex'), 64, Ni);
if ~ok, fail('img_exp_out.hex format'); end
[diI2, ok] = read_hex_checked(fullfile(thisDir,'img_exp_disp_int.hex'), 16, Ni);
if ~ok, fail('img_exp_disp_int.hex format'); end
[coI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_conf.hex'), 8, Ni);
if ~ok, fail('img_exp_conf.hex format'); end
[dsI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_disp_sub.hex'), 16, Ni);
if ~ok, fail('img_exp_disp_sub.hex format'); end
[dfI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_disp_final.hex'), 16, Ni);
if ~ok, fail('img_exp_disp_final.hex format'); end
[vrI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_valid_raw.hex'), 4, Ni);
if ~ok, fail('img_exp_valid_raw.hex format'); end
[vfI, ok] = read_hex_checked(fullfile(thisDir,'img_exp_valid_filled.hex'), 4, Ni);
if ~ok, fail('img_exp_valid_filled.hex format'); end

% -------- img_pix vs source PNG pair ------------------------------------
leftFile  = fullfile(rootDir,'test_img','gray','left_gray_resize.png');
rightFile = fullfile(rootDir,'test_img','gray','right_gray_resize.png');
Lf = imread(leftFile);  Rf = imread(rightFile);
if ndims(Lf)==3, Lf = rgb2gray(Lf); end
if ndims(Rf)==3, Rf = rgb2gray(Rf); end
Lf = im2uint8(Lf); Rf = im2uint8(Rf);
if ~(size(Lf,1)==Hi && size(Lf,2)==Wi)
    Lf = imresize(Lf, [Hi Wi], 'bilinear');
    Rf = imresize(Rf, [Hi Wi], 'bilinear');
end
Limg = reshape(uint8(bitand(pixI, uint32(255))), Wi, Hi).';
Rimg = reshape(uint8(bitshift(pixI, -8)), Wi, Hi).';
pixVsPng = mism(Limg, Lf) + mism(Rimg, Rf);
if pixVsPng ~= 0
    fail('img_pix.hex differs from source PNG pair (%d)', pixVsPng);
end

% -------- census spot checks (1000 deterministic pixels) ----------------
[lCen, ~] = read_hex_checked(fullfile(thisDir,'img_l_census.hex'), 24, Ni);
[rCen, ~] = read_hex_checked(fullfile(thisDir,'img_r_census.hex'), 24, Ni);
lCenM = reshape(lCen, Wi, Hi).';
rCenM = reshape(rCen, Wi, Hi).';
borderOk = all(all(lCenM([1 2 Hi-1 Hi],:)==0)) && all(all(lCenM(:,[1 2 Wi-1 Wi])==0)) && ...
           all(all(rCenM([1 2 Hi-1 Hi],:)==0)) && all(all(rCenM(:,[1 2 Wi-1 Wi])==0));
if ~borderOk, fail('census boundary not zero'); end
rng(12345,'twister');
rr = randi([1 Hi], 1000, 1);  cc = randi([1 Wi], 1000, 1);
cenMis = 0;
for k = 1:numel(rr)
    cenMis = cenMis + (scalar_census(Limg, rr(k), cc(k)) ~= lCenM(rr(k),cc(k))) ...
                    + (scalar_census(Rimg, rr(k), cc(k)) ~= rCenM(rr(k),cc(k)));
end
if cenMis ~= 0
    fail('census spot-check mismatches = %d', cenMis);
end

% -------- legacy int reference == new int stage -------------------------
[legacyDisp, ok] = read_hex_checked(fullfile(thisDir,'img_exp_disp.hex'), 16, Ni);
if ~ok, fail('img_exp_disp.hex format'); end
legacyMismatch = mism(legacyDisp, diI2);
if legacyMismatch ~= 0
    fail('img_exp_disp_int != legacy img_exp_disp (%d mismatches)', legacyMismatch);
end

% -------- independent backend from saved Ssum ---------------------------
mI = load(fullfile(thisDir,'img_reference.mat'), 'cfg','Ssum','dispMat');
cfgFromMat = mI.cfg;
resII = indep_backend(double(mI.Ssum), cfgFromMat);
imgMatch = struct();
imgMatch.disp_int     = mism(resII.disp_int.',  double(diI2));
imgMatch.confidence   = mism(resII.confidence.', double(coI));
imgMatch.disp_sub     = mism(resII.disp_sub.',   double(dsI));
imgMatch.disp_final   = mism(resII.disp_final.', double(dfI));
imgMatch.valid_raw    = mism(resII.valid_raw.',  logical(vrI));
imgMatch.valid_filled = mism(resII.valid_filled.', logical(vfI));
imgMatch.disp_vs_mat  = mism(mI.dispMat, reshape(diI2, Wi, Hi).');
imgMatch.packed_repack = mism(indep_pack(diI2,dsI,coI,vrI,vfI,dfI), outI);
[imgMatch.packed_unpack, rsvI] = indep_unpack_check(outI, diI2, dsI, coI, vrI, vfI, dfI);
if any(cell2mat(struct2cell(imgMatch)) ~= 0) || rsvI ~= 0
    fail('img: independent backend mismatches %s', ...
        mat2str(cell2mat(struct2cell(imgMatch))));
end

%% ======================================================================
%% Statistics from the hex files
%% ======================================================================
resFilesS = make_res(reshape(diS,Ws,Hs).', reshape(coS,Ws,Hs).', ...
    reshape(dsS,Ws,Hs).', reshape(dfS,Ws,Hs).', ...
    logical(reshape(vrS,Ws,Hs).'), logical(reshape(vfS,Ws,Hs).'), cfgSmall);
resFilesI = make_res(reshape(diI2,Wi,Hi).', reshape(coI,Wi,Hi).', ...
    reshape(dsI,Wi,Hi).', reshape(dfI,Wi,Hi).', ...
    logical(reshape(vrI,Wi,Hi).'), logical(reshape(vfI,Wi,Hi).'), cfgImg);

add('## Statistics (computed from the hex files)');
add('');
add('```');
add('%s', backend_stats_text('small', resFilesS, cfgSmall));
add('%s', backend_stats_text('img', resFilesI, cfgImg));
add('```');
add('');
add('## Independent self-check results (all expected 0)');
add('');
add('| Check | small (32x12) | img (640x480) |');
add('|---|---|---|');
add('| hex format: line count = W*H, exact width, LF | PASS | PASS |');
add('| packed out: unpacked fields vs stage files (6 fields) | %d | %d |', ...
    smallMatch.packed_unpack, imgMatch.packed_unpack);
add('| packed out: reserved bits [47:42] nonzero | %d | %d |', ...
    rsvS, rsvI);
add('| packed out: independent repack == out file | %d | %d |', ...
    smallMatch.packed_repack, imgMatch.packed_repack);
add('| stage 1 disp_int vs independent recompute | %d | %d |', ...
    smallMatch.disp_int, imgMatch.disp_int);
add('| stage 2 confidence vs independent recompute | %d | %d |', ...
    smallMatch.confidence, imgMatch.confidence);
add('| stage 3 disp_sub (Q12.4) vs independent recompute | %d | %d |', ...
    smallMatch.disp_sub, imgMatch.disp_sub);
add('| stage 4 disp_final (Q12.4) vs independent recompute | %d | %d |', ...
    smallMatch.disp_final, imgMatch.disp_final);
add('| valid_raw vs independent recompute | %d | %d |', ...
    smallMatch.valid_raw, imgMatch.valid_raw);
add('| valid_filled vs independent recompute | %d | %d |', ...
    smallMatch.valid_filled, imgMatch.valid_filled);
add('');
add('Small configuration independent full pipeline (from `small_pix.hex`):');
add('');
add('- census Lc/Rc mismatch vs `small_reference.mat`: %d / %d', frontS(1), frontS(2));
add('- matching cost mismatch: %d', frontS(3));
add('- Ssum mismatch: %d', frontS(4));
add('- WTA disp_int mismatch: %d', frontS(5));
add('');
add('Real image:');
add('');
add('- `img_pix.hex` bytes vs source PNG pair mismatches: %d', pixVsPng);
add('- census boundary-zero check (1=pass): %d; 1000-pixel scalar spot-check mismatches: %d', ...
    borderOk, cenMis);
add('- `img_exp_disp_int.hex` vs legacy `img_exp_disp.hex` mismatches: %d', legacyMismatch);
add('- `img_exp_disp_int.hex` vs `img_reference.mat` dispMat mismatches: %d', imgMatch.disp_vs_mat);
add('- integer SGM stage is the unchanged legacy 4-path reference (already bit-exact vs RTL);');
add('  backend stages above are independently re-derived from the saved Ssum and all match.');
add('');
add('Backend variant checks on the small configuration (`sgm_backend_ref` vs independent model):');
add('');
add('| BACKEND_CFG / option | mismatches |');
add('|---|---|');
names = {'0000 no backend','0001 subpix only','0010 fill only (nearest)', ...
    '1011 linear residual fill','0011 fill_max_dist=2','0111 median (nearest)', ...
    '1111 linear residual + median','1011 linear residual + fill_max_dist=2'};
names{end+1} = '0011 fill_max_dist=1 (unfilled branch)';
for v = 1:numel(names)
    add('| %s | %d |', names{v}, variantMismatch(v));
end
add('');

if isempty(problems)
    add('**RESULT: PASS** - all self-checks are 0 mismatches.');
else
    add('**RESULT: FAIL** - %d problem(s):', numel(problems));
    for k = 1:numel(problems)
        add('- %s', problems{k});
    end
end

fid = fopen(fullfile(thisDir,'backend_stats.md'), 'w');
if fid < 0, error('cannot write backend_stats.md'); end
fprintf(fid, '%s\n', report{:});
fclose(fid);

if isempty(problems)
    fprintf('\n[verify_vectors] PASS - all checks 0 mismatches; report: backend_stats.md\n');
else
    error('[verify_vectors] FAIL: %s', strjoin(problems, '; '));
end

    % Nested helpers: access the report/problems accumulators.  All other
    % helpers below are local functions (separate workspaces) so their
    % local variables can never clobber variables of this function.
    function add(fmt, varargin)
        report{end+1} = sprintf(fmt, varargin{:});
    end

    function fail(fmt, varargin)
        msg = sprintf(fmt, varargin{:});
        problems{end+1} = msg;
        fprintf(2, 'FAIL: %s\n', msg);
    end
end

%% ================= independent local helpers ============================
function n = mism(a, b)
    n = sum(a(:) ~= b(:));
end

function C = indep_census(img)
        [H, W] = size(img);
        C = zeros(H, W, 'uint32');
        for r = 1:H
            for c = 1:W
                code = uint32(0);
                for dr = -2:2
                    for dc = -2:2
                        if dr == 0 && dc == 0, continue; end
                        rr = r + dr;  cc = c + dc;
                        val = uint8(0);
                        if rr >= 1 && rr <= H && cc >= 1 && cc <= W
                            val = img(rr, cc);
                        end
                        code = bitshift(code, 1);
                        if val > img(r, c)
                            code = code + uint32(1);
                        end
                    end
                end
                C(r, c) = code;
            end
        end
        C([1 2 H-1 H], :) = 0;
        C(:, [1 2 W-1 W]) = 0;
end

function C = indep_cost(Lc, Rc, H, W, D, INVALID)
        C = zeros(H, W, D);
        for r = 1:H
            for c = 1:W
                for d0 = 0:D-1
                    if (c - 1) >= d0
                        x = bitxor(Lc(r, c), Rc(r, c - d0));
                        C(r, c, d0+1) = sum(bitget(x, 1:24));
                    else
                        C(r, c, d0+1) = INVALID;
                    end
                end
            end
        end
end

function [Ssum, disp] = indep_sgm(C, H, W, D, P1, P2)
        Lp = zeros(H, W, D, 4);
        for r = 1:H
            for c = 1:W
                for p = 1:4
                    switch p
                        case 1, pr = r;     pc = c - 1;
                        case 2, pr = r - 1; pc = c - 1;
                        case 3, pr = r - 1; pc = c;
                        case 4, pr = r - 1; pc = c + 1;
                    end
                    if pr < 1 || pr > H || pc < 1 || pc > W
                        Lp(r, c, :, p) = C(r, c, :);
                    else
                        prev = squeeze(Lp(pr, pc, :, p));
                        mp = min(prev);
                        for d = 1:D
                            v = prev(d) - mp;
                            if d > 1, v = min(v, prev(d-1) - mp + P1); end
                            if d < D, v = min(v, prev(d+1) - mp + P1); end
                            v = min(v, P2);
                            v = max(v, 0);
                            Lp(r, c, d, p) = C(r, c, d) + v;
                        end
                    end
                end
            end
        end
        Ssum = sum(Lp, 4);
        disp = zeros(H, W);
        for r = 1:H
            for c = 1:W
                [~, idx] = min(squeeze(Ssum(r, c, :)));
                disp(r, c) = idx - 1;
            end
        end
    end

    function R = indep_backend(Ssum, cfg)
        [H, W, D] = size(Ssum);
        st = cfg;
        if ~isfield(st,'sub_frac_bits'), st.sub_frac_bits = 4; end
        subpixel_en = bitand(st.backend_cfg, 1) ~= 0;
        hole_en     = bitand(st.backend_cfg, 2) ~= 0;
        fill_mode   = bitand(st.backend_cfg, 8) ~= 0;
        th = st.conf_thresh;
        fmd = st.fill_max_dist;
        S = double(Ssum);
        % sort-based WTA; second minimum only over feasible d <= column
        [sv, ord] = sort(S, 3);
        best = sv(:,:,1);
        di = ord(:,:,1) - 1;
        Sf = S;
        for dd = 1:D-1
            Sf(:, 1:min(dd,W), dd+1) = inf;
        end
        linMin = sub2ind([H W D], repmat((1:H)', 1, W), repmat(1:W, H, 1), ord(:,:,1));
        Sf(linMin) = inf;
        second = min(Sf, [], 3);
        co = min(max(second - best, 0), 255);
        co(isinf(second)) = 0;
        borderValid = false(H, W);
        if (W >= 2*D)
            left_guard = min(D - 1, 24);
        else
            left_guard = 2;
        end
        if (H >= 5) && (W >= 5)
            c0 = left_guard + 1;
            c1 = W - 2;
            if c0 <= c1
                borderValid(3:H-2, c0:c1) = true;
            end
        end
        vr = (co >= th) & borderValid;
        % scalar Q12.4 parabola in double (all values are small integers)
        sub = zeros(H, W);
        for r = 1:H
            for c = 1:W
                d0 = di(r, c);
                delta = 0;
                if subpixel_en && d0 >= 1 && d0 <= D-2
                    c0 = S(r, c, d0+1);
                    cm = S(r, c, d0);
                    cp = S(r, c, d0+2);
                    den = 2*(cm + cp - 2*c0);
                    num = (cm - cp) * 16;
                    if den ~= 0
                        delta = sign(num) * floor((abs(num) + den/2) / den);
                    end
                    delta = max(min(delta, 8), -8);
                end
                v = d0*16 + delta;
                sub(r, c) = max(0, min(v, (D-1)*16));
            end
        end
        % hole fill (SPEC v0.3 2.5): scalar independent implementation of
        % the 2 global synchronous 3x3 distance-weighted rounds (all pixels
        % of a round read only the previous round state), then the
        % cummax/cummin row fallback on the post-round residual holes.
        fin = zeros(H, W);
        vf = false(H, W);
        vAp = logical(vr);
        if ~hole_en
            fin(vr) = sub(vr);
            vf = vr;
        else
            w3 = [1 2 1; 2 0 2; 1 2 1];   % centre excluded below
            curVal = sub;
            curVld = vr;
            for pass = 1:2
                nxtVal = zeros(H, W);
                nxtVld = false(H, W);
                for r = 1:H
                    for c = 1:W
                        if curVld(r, c)
                            nxtVal(r, c) = curVal(r, c);
                            nxtVld(r, c) = true;
                            continue;
                        end
                        num = 0;  den = 0;
                        for dr = -1:1
                            for dc = -1:1
                                if dr == 0 && dc == 0, continue; end
                                rr = r + dr;  cc = c + dc;
                                if rr < 1 || rr > H || cc < 1 || cc > W
                                    continue;
                                end
                                if curVld(rr, cc)
                                    w = w3(dr + 2, dc + 2);
                                    num = num + w * curVal(rr, cc);
                                    den = den + w;
                                end
                            end
                        end
                        if den > 0
                            % round half up: floor((2*num + den)/(2*den))
                            nxtVal(r, c) = floor((2*num + den) / (2*den));
                            nxtVld(r, c) = true;
                        else
                            nxtVal(r, c) = 0;
                            nxtVld(r, c) = false;
                        end
                    end
                end
                curVal = nxtVal;
                curVld = nxtVld;
            end
            vAp = curVld;
            for r = 1:H
                v = curVld(r, :);
                ds = curVal(r, :);
                cols = 1:W;
                prevL = cummax(v .* cols);
                arr = cols;  arr(~v) = inf;
                nextR = flip(cummin(flip(arr)));
                fr = zeros(1, W);  fvf = false(1, W);
                for c = 1:W
                    if v(c)
                        fr(c) = ds(c);  fvf(c) = true;  continue;
                    end
                    pl = prevL(c);  nr = nextR(c);
                    dl = inf;  if pl > 0, dl = c - pl; end
                    dr = inf;  if isfinite(nr), dr = nr - c; end
                    if fmd > 0
                        if dl > fmd, dl = inf; end
                        if dr > fmd, dr = inf; end
                    end
                    if isinf(dl) && isinf(dr)
                        fr(c) = 0;  fvf(c) = false;
                    elseif isinf(dr)
                        fr(c) = ds(pl);  fvf(c) = true;
                    elseif isinf(dl)
                        fr(c) = ds(nr);  fvf(c) = true;
                    elseif ~fill_mode
                        if dl <= dr, fr(c) = ds(pl); else, fr(c) = ds(nr); end
                        fvf(c) = true;
                    else
                        vL = ds(pl);  vR = ds(nr);
                        fr(c) = floor((vL*dr + vR*dl + (dl+dr)/2) / (dl+dr));
                        fvf(c) = true;
                    end
                end
                fin(r, :) = fr;
                vf(r, :) = fvf;
            end
        end
        R = struct('disp_int', di, 'confidence', co, 'valid_raw', vr, ...
            'disp_sub', sub, 'disp_final', fin, 'valid_filled', vf, ...
            'valid_after_passes', vAp);
    end

    function R = indep_median3x3(inp)
        [H, W] = size(inp.disp_final);
        fin = zeros(H, W);
        vf = false(H, W);
        for r = 1:H
            for c = 1:W
                r0 = max(1, r-1);  r1 = min(H, r+1);
                c0 = max(1, c-1);  c1 = min(W, c+1);
                vals = inp.disp_final(r0:r1, c0:c1);
                m = inp.valid_filled(r0:r1, c0:c1);
                v = sort(vals(m));
                n = numel(v);
                if n == 0, continue; end
                if mod(n, 2) == 1
                    fin(r, c) = v((n+1)/2);
                else
                    fin(r, c) = floor((v(n/2) + v(n/2+1) + 1) / 2);
                end
                vf(r, c) = true;
            end
        end
        R = inp;
        R.disp_final = fin;
        R.valid_filled = vf;
    end

    function w = indep_pack(di, ds, co, vr, vf, df)
        w = uint64(di) + bitshift(uint64(ds), 16) + bitshift(uint64(co), 32) + ...
            bitshift(uint64(vr), 40) + bitshift(uint64(vf), 41) + ...
            bitshift(uint64(df), 48);
    end

    function [tot, rsvNonzero] = indep_unpack_check(out, di, ds, co, vr, vf, df)
        diU = uint16(bitand(out, uint64(65535)));
        dsU = uint16(bitand(bitshift(out, -16), uint64(65535)));
        coU = uint8(bitand(bitshift(out, -32), uint64(255)));
        vrU = uint32(bitand(bitshift(out, -40), uint64(1)));
        vfU = uint32(bitand(bitshift(out, -41), uint64(1)));
        rsv = uint32(bitand(bitshift(out, -42), uint64(63)));
        dfU = uint16(bitand(bitshift(out, -48), uint64(65535)));
        tot = mism(diU, di) + mism(dsU, ds) + mism(coU, co) + ...
              mism(vrU, uint32(vr)) + mism(vfU, uint32(vf)) + ...
              mism(dfU, df);
        rsvNonzero = sum(rsv ~= 0);
    end

    function R = make_res(di, co, ds, df, vr, vf, cfg)
        R = struct('disp_int', uint16(di), 'confidence', uint8(co), ...
            'disp_sub', uint16(ds), 'disp_final', uint16(df), ...
            'valid_raw', logical(vr), 'valid_filled', logical(vf), 'cfg', cfg);
    end

    function code = scalar_census(img, r, c)
        [H, W] = size(img);
        code = uint32(0);
        for dr = -2:2
            for dc = -2:2
                if dr == 0 && dc == 0, continue; end
                rr = r + dr;  cc = c + dc;
                val = uint8(0);
                if rr >= 1 && rr <= H && cc >= 1 && cc <= W
                    val = img(rr, cc);
                end
                code = bitshift(code, 1);
                if val > img(r, c), code = code + uint32(1); end
            end
        end
        if any(r == [1 2 H-1 H]) || any(c == [1 2 W-1 W])
            code = uint32(0);
        end
    end

function [v, ok] = read_hex_checked(fname, bits, expectedN)
    % Read a hex vector, strictly validating width / line count / LF endings.
    ok = true;
    nhex = ceil(bits/4);
    if ~exist(fname, 'file')
        error('read_hex_checked: missing file %s', fname);
    end
    s = fileread(fname);
    if isempty(s) || s(end) ~= char(10) || any(s == char(13))
        ok = false;
        error('read_hex_checked: %s must end with LF and contain no CR', fname);
    end
    lines = strsplit(s(1:end-1), char(10), 'CollapseDelimiters', false);
    n = numel(lines);
    if n ~= expectedN
        error('read_hex_checked: %s has %d lines, expected %d', fname, n, expectedN);
    end
    C = char(lines(:));
    if size(C,2) ~= nhex
        error('read_hex_checked: %s line width is not %d hex digits', fname, nhex);
    end
    isHex = (C >= '0' & C <= '9') | (C >= 'A' & C <= 'F') | (C >= 'a' & C <= 'f');
    if ~all(isHex(:))
        error('read_hex_checked: %s contains non-hex characters', fname);
    end
    if bits <= 32
        v = uint32(hex2dec(lines(:)));
    else
        hi = uint32(hex2dec(cellstr(C(:,1:8))));
        lo = uint32(hex2dec(cellstr(C(:,9:16))));
        v = bitor(bitshift(uint64(hi), 32), uint64(lo));
    end
end
