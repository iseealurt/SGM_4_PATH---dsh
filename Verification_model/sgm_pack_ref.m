function words = sgm_pack_ref(R)
% SGM_PACK_REF  Pack backend results into 64-bit output words (SPEC 2.7).
%   words = SGM_PACK_REF(R)
%   R struct with H x W fields disp_int, disp_sub, confidence,
%   valid_raw, valid_filled, disp_final.
%   Bit layout:
%     [15:0]  disp_int
%     [31:16] disp_sub
%     [39:32] confidence
%     [40]    valid_raw
%     [41]    valid_filled
%     [47:42] reserved 0
%     [63:48] disp_final

words = uint64(reshape(R.disp_int, size(R.disp_int)));
words = bitor(words, bitshift(uint64(R.disp_sub), 16));
words = bitor(words, bitshift(uint64(R.confidence), 32));
words = bitor(words, bitshift(uint64(double(R.valid_raw)), 40));
words = bitor(words, bitshift(uint64(double(R.valid_filled)), 41));
words = bitor(words, bitshift(uint64(R.disp_final), 48));
end
