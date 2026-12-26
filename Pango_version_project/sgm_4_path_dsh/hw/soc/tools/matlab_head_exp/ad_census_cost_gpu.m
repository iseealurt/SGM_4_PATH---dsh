function [C, tcost] = ad_census_cost_gpu(Lc,Rc,L,R,cfg,alpha,cap)
% GPU AD-Census cost volume: cost = round(alpha*censusHamming + (1-alpha)*ADcapTerm)
% Census codes are uint32 (24-bit); L/R uint8; output C HxWxD uint16 gpuArray.
t0=tic;
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID;
LcG=gpuArray(uint32(Lc)); RcG=gpuArray(uint32(Rc)); Lg=gpuArray(double(L)); Rg=gpuArray(double(R));
C=zeros(H,W,D,'uint16','gpuArray');
for d=1:D
    x=zeros(H,W,'uint32','gpuArray');
    x(:,d:W)=bitxor(LcG(:,d:W), RcG(:,1:W-d+1));
    pop=double(popcount24_gpu(x));
    extra=zeros(H,W,'double','gpuArray');
    extra(:,d:W)=min(abs(Lg(:,d:W)-Rg(:,1:W-d+1)),cap);
    Cc=uint16(round(alpha*pop + (1-alpha)*extra*24/cap));
    Cc(:,1:d-1)=uint16(INVALID);
    C(:,:,d)=Cc;
end
wait(gpuDevice);
tcost=toc(t0);
end