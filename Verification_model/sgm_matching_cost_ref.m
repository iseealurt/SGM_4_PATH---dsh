function C = sgm_matching_cost_ref(Lc, Rc, cfg)
% SGM_MATCHING_COST_REF  Hamming cost on 24-bit census + left-mask invalid cost.
%   C = SGM_MATCHING_COST_REF(Lc, Rc, cfg)
%   Lc/Rc : H x W uint32 census maps
%   cfg   : H, W, D, INVALID (SGM_INVALID_COST = 48)
%   C     : H x W x D uint16, C(r,c,d+1) is the cost at disparity d.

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
