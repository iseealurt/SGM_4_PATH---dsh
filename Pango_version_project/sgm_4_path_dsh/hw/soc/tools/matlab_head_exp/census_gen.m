function C = census_gen(img, half)
if nargin<2, half=2; end
[h,w]=size(img); img=uint8(img); nbits=(2*half+1)^2-1;
P=zeros(h+2*half,w+2*half,'uint8'); P(half+1:h+half,half+1:w+half)=img;
C=zeros(h,w,'uint64'); bitPos=nbits-1;
for dr=-half:half
 for dc=-half:half
  if dr==0 && dc==0, continue; end
  N=P((1:h)+half+dr,(1:w)+half+dc);
  C=bitor(C,bitshift(uint64(N>img),bitPos)); bitPos=bitPos-1;
 end
end
C(1:half,:)=0; C(end-half+1:end,:)=0; C(:,1:half)=0; C(:,end-half+1:end)=0;
end