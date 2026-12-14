function run_golden_all()
% RUN_GOLDEN_ALL  Regenerate all golden vectors and run the self-check.
%   cd Verification_model
%   run_golden_all
%
% Runs:
%   1. small_flow             -> small_pix/small_exp_* (32x12, D=32)
%   2. sgm_img_flow(640,480,32) -> img_pix/img_exp_* (+ legacy census/disp)
%   3. verify_vectors         -> independent checks + backend_stats.md

small_flow();
sgm_img_flow(640, 480, 32);
verify_vectors();
end
