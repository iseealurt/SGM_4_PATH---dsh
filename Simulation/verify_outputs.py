import os, struct
import numpy as np
from PIL import Image

# Repository root = parent of the directory holding this script
base = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
vm = os.path.join(base, 'Verification_model')
out = os.path.join(base, 'test_img', 'disparity')
W,H = 640,480

def read_hex(path):
    vals=[]
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            line=line.strip()
            if not line or line.startswith('//'):
                continue
            vals.append(int(line,16))
    return np.array(vals, dtype=np.uint16)

exp = read_hex(os.path.join(vm,'img_exp_disp.hex'))
got = read_hex(os.path.join(vm,'img_got_disp.hex'))
assert exp.size == got.size == W*H, (exp.size, got.size)
diff = np.abs(got.astype(np.int32) - exp.astype(np.int32))
bad = np.where(diff != 0)[0]
print('pixels', exp.size)
print('mismatches', len(bad))
print('rate %', 100.0*len(bad)/exp.size)
print('MAE', diff.mean())
print('max abs', diff.max())
print('first bad (r,c) got exp:', [(int(i//W), int(i%W), int(got[i]), int(exp[i])) for i in bad[:10]])

# Verify PNG raws match the hex streams (row-major, 16-bit PNG)
for name, arr in [('matlab_disparity_raw.png', exp), ('dut_disparity_raw.png', got)]:
    img = np.array(Image.open(os.path.join(out, name))).astype(np.int32)
    ref = arr.reshape(H, W)  # hex is row-major -> H x W
    # PIL array is H x W, each entry = disparity
    ok = np.array_equal(img, ref.astype(np.int32))
    print(name, 'matches hex:', ok, 'range', int(img.min()), int(img.max()))
