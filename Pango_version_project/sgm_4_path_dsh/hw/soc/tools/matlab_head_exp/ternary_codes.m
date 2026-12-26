function [Cg,Cl] = ternary_codes(img,t)
% Ternary Census (deadband t): Cg = N > center+t, Cl = N < center-t (24 bits, 5x5).
if nargin<2, t=2; end
[h,w]=size(img); img=uint8(img); P=zeros(h+4,w+4,'uint8'); P(3:h+2,3:w+2)=img;
Cg=zeros(h,w,'uint64'); Cl=zeros(h,w,'uint64'); bp=23;
for dr=-2:2, for dc=-2:2, if dr==0 && dc==0, continue; end
    N=P((1:h)+2+dr,(1:w)+2+dc);
    Cg=bitor(Cg,bitshift(uint64(N>img+t),bp));
    Cl=bitor(Cl,bitshift(uint64(N+t<img),bp));
    bp=bp-1;
end, end
Cg(1:2,:)=0; Cg(end-1:end,:)=0; Cg(:,1:2)=0; Cg(:,end-1:end)=0;
Cl(1:2,:)=0; Cl(end-1:end,:)=0; Cl(:,1:2)=0; Cl(:,end-1:end)=0;
end