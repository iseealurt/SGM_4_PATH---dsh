function p = popcount24_gpu(x)
% SWAR popcount for 24-bit values packed in uint32 gpuArray.
x = x - bitand(bitshift(x,-1), uint32(hex2dec('55555555')));
x = bitand(x, uint32(hex2dec('33333333'))) + bitand(bitshift(x,-2), uint32(hex2dec('33333333')));
x = bitand(x + bitshift(x,-4), uint32(hex2dec('0F0F0F0F')));
x = x + bitshift(x,-8);
x = x + bitshift(x,-16);
p = bitand(x, uint32(63));
end