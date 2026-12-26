function p = popcount64(x)
L=zeros(1,256); for i=0:255, L(i+1)=sum(dec2bin(i)=='1'); end
p=zeros(size(x),'uint16');
for k=0:7
 sh=bitshift(x, -(8*k));
 p = p + uint16(L(double(bitand(sh,uint64(255)))+1));
end
end