function [dispMat, Ssum] = sgm_4path_ref(C, cfg)
% SGM_4PATH_REF  Bit-exact MATLAB prototype of the sgm_new_4 recurrence.
%   [dispMat, Ssum] = SGM_4PATH_REF(C, cfg)
%   Lr(p,d) = C(p,d) + min(Lr(prev,d),
%                          Lr(prev,d-1)+P1,
%                          Lr(prev,d+1)+P1,
%                          min_k Lr(prev,k)+P2)
%             - min_k Lr(prev,k)
%   Boundary previous vector = all zeros (Lr = C).
%   Paths: Lr0 (r,c-1), Lr1 (r-1,c-1), Lr2 (r-1,c), Lr3 (r-1,c+1).
%   WTA: smallest d wins ties.  dispMat is 0-based disparity (uint16).
%   Ssum : H x W x D uint32 aggregate cost.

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
