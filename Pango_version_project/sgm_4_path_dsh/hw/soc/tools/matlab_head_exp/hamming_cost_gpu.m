function [C, tcost] = hamming_cost_gpu(Lc,Rc,cfg,nbits)
% GPU 24-bit Census/ternary Hamming cost, normalized to 0..24.
t0=tic; H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID; scale=24/nbits;
Lcg=gpuArray(uint32(Lc)); Rcg=gpuArray(uint32(Rc));
C=zeros(H,W,D,'uint16','gpuArray');
for d=1:D
    x=zeros(H,W,'uint32','gpuArray');
    x(:,d:W)=bitxor(Lcg(:,d:W), Rcg(:,1:W-d+1));
    pop=double(popcount24_gpu(x));
    Cc=uint16(round(pop*scale)); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
wait(gpuDevice); tcost=toc(t0);
end