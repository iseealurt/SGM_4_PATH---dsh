function gen_stereoparams_rect_lut()
% Regenerate the Q4.3 rectification LUTs from the MATLAB stereoParams object.
% Uses the exact rectification rotations R1/R2 and rectified camera intrinsics
% returned by rectifyStereoImages(...,'OutputView','full'), then crops a
% 640x480 window of that full view (ox=28, oy=8, zero-based) to fit the RTL.
% Output: hw/soc/sim/link/assets/calib_lut/stereoParams_rectification_lut_{left,right}.raw
% Layout: row-major interleaved signed int8 [dx, dy], Q4.3 pixels, 614400 B/eye.
HERE = fileparts(mfilename('fullpath'));
PROJ = fullfile(HERE, '..', '..', '..');
REPO = fullfile(HERE, '..', '..', '..', '..');
CAL = fullfile(REPO, 'Reference_project', 'PGL50H', 'calibration');
ASSETS = fullfile(PROJ, 'hw', 'soc', 'sim', 'link', 'assets');
OUT = fullfile(ASSETS, 'calib_lut');
if ~exist(OUT, 'dir'), mkdir(OUT); end

S = load(fullfile(CAL, 'stereo_calibration_results.mat'));
sp = S.stereoParams;
I1 = imread(fullfile(ASSETS, 'real_left_640x480.png'));
I2 = imread(fullfile(ASSETS, 'real_right_640x480.png'));
[~, ~, ~, cam1, cam2, R1, R2] = rectifyStereoImages(I1, I2, sp, 'OutputView', 'full');
p1 = sp.CameraParameters1; p2 = sp.CameraParameters2;
K1 = p1.IntrinsicMatrix'; K2 = p2.IntrinsicMatrix';
k1 = [p1.RadialDistortion, 0]; k2 = [p2.RadialDistortion, 0];
t1 = p1.TangentialDistortion; t2 = p2.TangentialDistortion;
Krect1 = cam1(1:3, 1:3); Krect2 = cam2(1:3, 1:3);
ox = 28; oy = 8;
[xx, yy] = meshgrid(0:639, 0:479);
u = xx + ox - 1; v = yy + oy - 1;
[dxL, dyL] = make_delta(u, v, Krect1, R1, K1, k1, t1, xx, yy);
[dxR, dyR] = make_delta(u, v, Krect2, R2, K2, k2, t2, xx, yy);
write_raw(fullfile(OUT, 'stereoParams_rectification_lut_left.raw'), dxL, dyL);
write_raw(fullfile(OUT, 'stereoParams_rectification_lut_right.raw'), dxR, dyR);
fprintf('R1=\n'); disp(R1); fprintf('R2=\n'); disp(R2);
fprintf('Krect1=\n'); disp(Krect1); fprintf('Krect2=\n'); disp(Krect2);
fprintf('crop ox=%d oy=%d; left dx %d..%d dy %d..%d; right dx %d..%d dy %d..%d\n', ...
    ox, oy, min(dxL(:)), max(dxL(:)), min(dyL(:)), max(dyL(:)), ...
    min(dxR(:)), max(dxR(:)), min(dyR(:)), max(dyR(:)));
end

function [dx, dy] = make_delta(u, v, Kr, R, K, k, p, xx, yy)
xr = (u - Kr(1,3)) / Kr(1,1);
yr = (v - Kr(2,3)) / Kr(2,2);
Qr = cat(3, xr, yr, ones(size(xr)));
% inverse rectification rotation: original ray = R^T * rectified ray
P = zeros(size(Qr));
for i = 1:3
    P(:,:,i) = R(1,i)*Qr(:,:,1) + R(2,i)*Qr(:,:,2) + R(3,i)*Qr(:,:,3);
end
X = P(:,:,1) ./ P(:,:,3); Y = P(:,:,2) ./ P(:,:,3);
r2 = X.*X + Y.*Y;
rad = 1 + k(1)*r2 + k(2)*r2.*r2 + k(3)*r2.*r2.*r2;
xd = X.*rad + 2*p(1).*X.*Y + p(2).*(r2 + 2*X.*X);
yd = Y.*rad + p(1).*(r2 + 2*Y.*Y) + 2*p(2).*X.*Y;
us = K(1,1)*xd + K(1,3);
vs = K(2,2)*yd + K(2,3);
dx = int8(max(min(round((us - xx) * 8), 127), -128));
dy = int8(max(min(round((vs - yy) * 8), 127), -128));
end

function write_raw(path, dx, dy)
buf = zeros(size(dx,1), size(dx,2)*2, 'int8');
buf(:, 1:2:end) = dx;
buf(:, 2:2:end) = dy;
fid = fopen(path, 'wb');
if fid < 0, error('cannot open %s', path); end
fwrite(fid, buf.', 'int8');
fclose(fid);
end
