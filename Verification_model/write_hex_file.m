function write_hex_file(fname, data, bits)
% WRITE_HEX_FILE  Write one hex word per line (uppercase, zero padded, no 0x).
%   fname : output path
%   data  : numeric vector, raster order
%   bits  : word width in bits (4 -> 1 digit, 16 -> 4 digits, 64 -> 16 digits)
%   64-bit values are written from two 32-bit halves so that no double
%   precision conversion can lose bits (values > 2^53).

fid = fopen(fname,'w');
if fid < 0
    error('cannot open %s', fname);
end
nhex = ceil(bits/4);
if bits > 32
    if nhex ~= 16
        error('write_hex_file: unsupported width %d bits', bits);
    end
    for k = 1:numel(data)
        w  = uint64(data(k));
        hi = uint32(bitshift(w, -32));
        lo = uint32(bitand(w, uint64(4294967295)));
        fprintf(fid, '%08X%08X\n', hi, lo);
    end
else
    for k = 1:numel(data)
        fprintf(fid, '%0*X\n', nhex, data(k));
    end
end
fclose(fid);
end
