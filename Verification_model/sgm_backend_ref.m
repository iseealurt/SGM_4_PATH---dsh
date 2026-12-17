function R = sgm_backend_ref(Ssum, cfg)
% SGM_BACKEND_REF  Integer-exact backend reference (SPEC_backend_axi_sv v0.3 2.3-2.6).
%   R = SGM_BACKEND_REF(Ssum, cfg)
%   Ssum : H x W x D aggregate SGM cost (uint32 or exact-integer double)
%   cfg  : struct with fields
%            D               disparity levels (default size(Ssum,3))
%            conf_thresh     CONF_THRESH, 8-bit, default 8
%            backend_cfg     BACKEND_CFG 4-bit, default 4'b0011
%                            [0] SUBPIXEL_EN [1] HOLE_FILL_EN
%                            [2] MEDIAN_EN    [3] FILL_MODE (0 nearest,1 linear;
%                            residual row fallback only, after the 3x3 passes)
%            fill_max_dist   FILL_MAX_DIST, 0 = whole row (default 0)
%            sub_frac_bits   SUB_FRAC_BITS, default 4
%            fill_passes     FILL_PASSES, number of global synchronous 3x3
%                            distance-weighted fill rounds (default 2)
%   Returns struct R with H x W fields:
%     disp_int uint16, confidence uint8, valid_raw logical,
%     disp_sub uint16, disp_final uint16, valid_filled logical,
%     valid_after_passes logical (after the 3x3 rounds, before row fallback)
%
%   HOLE_FILL_EN=1 algorithm (SPEC 2.5):
%     1) cur_val=disp_sub, cur_valid=valid_raw.
%     2) FILL_PASSES (=2) global synchronous 3x3 rounds.  Pixels with
%        cur_valid=1 keep cur_val.  Otherwise, 8 neighbours with
%        cur_valid=1 are summed with weights orthogonal=2, diagonal=1
%        (kernel [1 2 1;2 0 2;1 2 1], centre excluded, out-of-frame
%        ignored).  den>0: next_val=floor((2*num+den)/(2*den)),
%        next_valid=1; den=0: next_val=0, next_valid=0.  All pixels in a
%        round use the previous round's cur state (no in-round chaining).
%     3) Row fallback for pixels still invalid after the rounds: nearest
%        valid in the row (left/right), FILL_MAX_DIST limit, FILL_MODE=0
%        nearest (tie -> left), FILL_MODE=1 linear rounded half up.
%
% All arithmetic is integer (int64) - no floating point is used for any
% value, so the result is bit-exact against the RTL integer rules.

% ------------------------------ configuration ---------------------------
D = size(Ssum, 3);
if isfield(cfg,'D') && ~isempty(cfg.D)
    D = cfg.D;
end
conf_thresh = 8;
if isfield(cfg,'conf_thresh'), conf_thresh = cfg.conf_thresh; end
backend_cfg = 3;
if isfield(cfg,'backend_cfg'), backend_cfg = cfg.backend_cfg; end
fill_max_dist = 0;
if isfield(cfg,'fill_max_dist'), fill_max_dist = cfg.fill_max_dist; end
sub_frac_bits = 4;
if isfield(cfg,'sub_frac_bits'), sub_frac_bits = cfg.sub_frac_bits; end
fill_passes = 2;
if isfield(cfg,'fill_passes') && ~isempty(cfg.fill_passes), fill_passes = cfg.fill_passes; end

subpixel_en = bitand(backend_cfg, 1) ~= 0;
hole_en     = bitand(backend_cfg, 2) ~= 0;
median_en   = bitand(backend_cfg, 4) ~= 0;
fill_mode   = bitand(backend_cfg, 8) ~= 0;   % 0 = nearest, 1 = linear

[H, W, Dsz] = size(Ssum);
if Dsz ~= D
    error('sgm_backend_ref: cfg.D (%d) ~= size(Ssum,3) (%d)', D, Dsz);
end
S = int64(Ssum);   % exact copy; SGM costs are small integers
Q = int64(2)^sub_frac_bits;

% ------------------------------ WTA + winner margin ---------------------
[best, dIdx] = min(S, [], 3);     % min() returns smallest index on ties
d0 = int64(dIdx) - 1;             % 0-based integer disparity

if D >= 2
    tmp = S;
    linMin = sub2ind([H W D], repmat((1:H)', 1, W), repmat(1:W, H, 1), dIdx);
    tmp(linMin) = intmax('int64');   % mask d* so second = min_{d != d*}
    % Left mask makes d > column infeasible; invalid-cost candidates must
    % not be counted as the runner-up (otherwise border margin is inflated).
    for dd = 1:D-1
        tmp(:, 1:min(dd, W), dd+1) = intmax('int64');
    end
    second = min(tmp, [], 3);
    % second = min_{d != d*} Ssum[d]; if a tie exists second == best.
    confidence = min(max(second - best, 0), 255);
    confidence(second == intmax('int64')) = 0;
else
    % D = 1: no other disparity; SPEC 2.3 -> confidence = 0
    confidence = zeros(H, W, 'int64');
end
conf_u8 = uint8(confidence);
% Outer 2 rows/cols have zero census; the first D-1 columns cannot observe
% the full disparity range because the right reference is outside the frame.
borderValid = false(H, W);
if isfield(cfg,'left_guard') && ~isempty(cfg.left_guard)
    left_guard = cfg.left_guard;
elseif (W >= 2*D)
    left_guard = min(D - 1, 24);
else
    left_guard = 2;
end
if (H >= 5) && (W >= 5)
    c0 = left_guard + 1;     % 0-based col >= left_guard
    c1 = W - 2;              % 1-based last column before right 2-col border
    if c0 <= c1
        borderValid(3:H-2, c0:c1) = true;
    end
end
valid_raw = (confidence >= int64(conf_thresh)) & borderValid;

% ------------------------------ sub-pixel parabola (Q12.4) --------------
% delta_q = sign(num) * floor((abs(num) + den/2) / den)
% num = (c- - c+) * 2^4, den = 2*(c- + c+ - 2*c0), den is even.
disp_sub = d0 * Q;
if subpixel_en
    interior = (d0 >= 1) & (d0 <= D-2);
    idx = find(interior);
    if ~isempty(idx)
        [rr, cc] = ind2sub([H W], idx);
        dm = dIdx(idx);
        idx0 = sub2ind([H W D], rr, cc, dm);
        idxm = sub2ind([H W D], rr, cc, dm - 1);
        idxp = sub2ind([H W D], rr, cc, dm + 1);
        c0 = S(idx0);
        cm = S(idxm);
        cp = S(idxp);
        den = 2 * (cm + cp - 2*c0);          % non-negative (local minimum)
        num = (cm - cp) * Q;                 % signed
        delta = zeros(size(num), 'int64');
        nz = den ~= 0;
        if any(nz)
            halfway = idivide(den(nz), int64(2), 'floor');   % den even
            mag = idivide(abs(num(nz)) + halfway, den(nz), 'floor');
            delta(nz) = sign(num(nz)) .* mag;                % half away from 0
        end
        delta = min(max(delta, -Q/2), Q/2);  % clamp to [-8, +8] for Q=16
        disp_sub(idx) = d0(idx) * Q + delta;
    end
end
disp_sub = min(max(disp_sub, 0), (D-1)*Q);

% ------------------------------ hole filling ----------------------------
disp_final = zeros(H, W, 'int64');
valid_filled = false(H, W);
valid_after_passes = logical(valid_raw);
if ~hole_en
    disp_final(valid_raw) = disp_sub(valid_raw);
    valid_filled = valid_raw;
else
    % -------- steps 1-2: FILL_PASSES global 3x3 weighted rounds --------
    % Kernel weights: orthogonal = 2, diagonal = 1, centre excluded.
    offs = [-1 -1 1; -1 0 2; -1 1 1; 0 -1 2; 0 1 2; ...
             1 -1 1;  1 0 2; 1  1 1];
    cur_val = disp_sub;
    cur_valid = valid_raw;
    for pass = 1:fill_passes
        num = zeros(H, W, 'int64');
        den = zeros(H, W, 'int64');
        for k = 1:size(offs,1)
            dr = offs(k,1);  dc = offs(k,2);  w = offs(k,3);
            if dr < 0
                rd = 2:H;  rs = 1:H-1;
            elseif dr > 0
                rd = 1:H-1;  rs = 2:H;
            else
                rd = 1:H;  rs = 1:H;
            end
            if dc < 0
                cd = 2:W;  cs = 1:W-1;
            elseif dc > 0
                cd = 1:W-1;  cs = 2:W;
            else
                cd = 1:W;  cs = 1:W;
            end
            vm = int64(cur_valid(rs, cs));
            num(rd, cd) = num(rd, cd) + int64(w) * cur_val(rs, cs) .* vm;
            den(rd, cd) = den(rd, cd) + int64(w) * vm;
        end
        next_val = zeros(H, W, 'int64');
        next_valid = cur_valid;
        has = den > 0;
        next_val(has) = idivide(2*num(has) + den(has), 2*den(has), 'floor');
        next_val(cur_valid) = cur_val(cur_valid);
        next_valid(has) = true;
        cur_val = next_val;
        cur_valid = next_valid;
    end
    valid_after_passes = logical(cur_valid);

    % -------- step 3: row-wise fallback for residual holes ---------------
    for r = 1:H
        rowValid = cur_valid(r, :);
        rowSub = cur_val(r, :);
        % nearest valid strictly to the left / right (row local scan)
        dL = inf(1, W);  vL = zeros(1, W, 'int64');
        dR = inf(1, W);  vR = zeros(1, W, 'int64');
        last = 0;
        for c = 1:W
            if last > 0
                dL(c) = c - last;
                vL(c) = rowSub(last);
            end
            if rowValid(c), last = c; end
        end
        last = W + 1;
        for c = W:-1:1
            if last <= W
                dR(c) = last - c;
                vR(c) = rowSub(last);
            end
            if rowValid(c), last = c; end
        end
        finRow = zeros(1, W, 'int64');
        vfRow = false(1, W);
        for c = 1:W
            if rowValid(c)
                finRow(c) = rowSub(c);
                vfRow(c) = true;
                continue;
            end
            a = dL(c);   % left distance
            b = dR(c);   % right distance
            if fill_max_dist > 0
                if a > fill_max_dist, a = inf; end
                if b > fill_max_dist, b = inf; end
            end
            if isinf(a) && isinf(b)
                finRow(c) = 0;
                vfRow(c) = false;
            elseif isinf(b) || (~isinf(a) && a <= b)
                % only left, or nearest is left (tie d_L == d_R -> left)
                if fill_mode && ~isinf(a) && ~isinf(b)
                    % both sides exist: linear interpolation
                    A = vL(c)*int64(b) + vR(c)*int64(a);
                    den = int64(a + b);
                    % floor((A + den/2) / den), exact with integers:
                    finRow(c) = idivide(2*A + den, 2*den, 'floor');
                else
                    finRow(c) = vL(c);
                end
                vfRow(c) = true;
            else
                % b finite and (a infinite or a > b)
                if fill_mode && ~isinf(a)
                    A = vL(c)*int64(b) + vR(c)*int64(a);
                    den = int64(a + b);
                    finRow(c) = idivide(2*A + den, 2*den, 'floor');
                else
                    finRow(c) = vR(c);
                end
                vfRow(c) = true;
            end
        end
        disp_final(r, :) = finRow;
        valid_filled(r, :) = vfRow;
    end
end

% ------------------------------ optional 3x3 median ---------------------
if median_en
    oldFinal = disp_final;
    oldVF = valid_filled;
    disp_final = zeros(H, W, 'int64');
    valid_filled = false(H, W);
    for r = 1:H
        r0 = max(1, r-1);  r1 = min(H, r+1);
        for c = 1:W
            c0 = max(1, c-1);  c1 = min(W, c+1);
            vals = oldFinal(r0:r1, c0:c1);
            m = oldVF(r0:r1, c0:c1);
            v = sort(vals(m));
            n = numel(v);
            if n == 0
                % valid_filled = 0, disp_final = 0
                continue;
            end
            if mod(n, 2) == 1
                disp_final(r, c) = v((n+1)/2);
            else
                % mean of the two middle values, round half up (四舍五入)
                disp_final(r, c) = idivide(v(n/2) + v(n/2+1) + 1, int64(2), 'floor');
            end
            valid_filled(r, c) = true;
        end
    end
end

% ------------------------------ result ----------------------------------
R.disp_int     = uint16(d0);
R.confidence   = conf_u8;
R.valid_raw    = logical(valid_raw);
R.disp_sub     = uint16(disp_sub);
R.disp_final   = uint16(disp_final);
R.valid_filled = logical(valid_filled);
R.cfg          = struct('D', D, 'conf_thresh', conf_thresh, ...
    'backend_cfg', backend_cfg, 'fill_max_dist', fill_max_dist, ...
    'sub_frac_bits', sub_frac_bits, 'fill_passes', fill_passes, ...
    'subpixel_en', subpixel_en, 'hole_fill_en', hole_en, ...
    'median_en', median_en, 'fill_mode', fill_mode);
R.valid_after_passes = valid_after_passes;
end
