function img = readPFM(filename, doFlip)
% Read Middlebury PFM disparity/flow file; default flip bottom-up to top-down.
if nargin<2, doFlip=true; end
fid=fopen(filename,'rb'); if fid<0, error('cannot open %s',filename); end
magic=fgetl(fid);
if ~(strcmp(magic,'Pf')||strcmp(magic,'PF')), fclose(fid); error('not PFM: %s',magic); end
dims=fgetl(fid); while ~isempty(dims) && dims(1)=='#', dims=fgetl(fid); end
v=sscanf(dims,'%d %d'); w=v(1); h=v(2);
scaleLine=fgetl(fid); scale=str2double(scaleLine);
if scale<0, endian='ieee-le'; else, endian='ieee-be'; end
data=fread(fid,w*h,'float32',endian); fclose(fid);
img=reshape(data,[w,h]).';
if doFlip, img=flipud(img); end
end