function run_golden_d128()
% RUN_GOLDEN_D128  Regenerate the full 640x480 D=128 golden vectors.
%   cd Verification_model
%   run_golden_d128
%
% Writes files with prefix 'img_d128' (img_d128_pix.hex,
% img_d128_exp_out.hex, img_d128_exp_*.hex, img_d128_backend_stats.txt,
% img_d128_reference.mat and img_d128_matlab_disparity_*.png) so the default
% D=32 img_* vectors are left untouched.
%
% This is used by the D=128 release regression (Verilator end-to-end run on
% the raw gray bitmap pair).
sgm_img_flow(640, 480, 128, 'img_d128');
end
