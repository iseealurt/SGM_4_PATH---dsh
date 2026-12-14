function C = census_5x5_ref(img, CBITS)
% CENSUS_5X5_REF  5x5 census transform, bit order identical to RTL census_5x5.
%   C = CENSUS_5X5_REF(img, CBITS)
%   img   : H x W 8-bit gray image
%   CBITS : census width (24 for 5x5, centre excluded)
%   bit23 = window p11, ..., bit0 = window p55 (row-major, strict >).
%   The outer 2 rows / 2 columns are forced to 0 (RTL boundary behaviour).
%   Out-of-window neighbours are treated as 0 (same as matrix_5x5 padding).

if nargin < 2
    CBITS = 24;
end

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
