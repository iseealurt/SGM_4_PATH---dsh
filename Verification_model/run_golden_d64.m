function run_golden_d64()
% RUN_GOLDEN_D64  Regenerate the full 640x480 D=64 golden vectors.
%   cd Verification_model
%   run_golden_d64
%
% Writes files with prefix 'img_d64' (img_d64_pix.hex,
% img_d64_exp_out.hex, img_d64_exp_*.hex, img_d64_backend_stats.txt,
% img_d64_reference.mat and img_d64_matlab_disparity_*.png) so the default
% D=32 img_* vectors are left untouched.
%
% D=64 covers the Adirondack foreground (GT max ~53.9 px at 640x480) and is
% the target range for the compressed-Q row-buffer deployment.
sgm_img_flow(640, 480, 64, 'img_d64');
end
