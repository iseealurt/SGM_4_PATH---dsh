function [C, tcost] = ternary_cost_gpu(TgL,TlL,TgR,TlR,cfg)
% GPU cost for ternary census: round((pop(xor gt)+pop(xor lt))*24/48) = round(pop/2).
t0=tic; H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID;
TgLg=gpuArray(uint32(TgL)); TgRg=gpuArray(uint32(TgR)); TlLg=gpuArray(uint32(TlL)); TlRg=gpuArray(uint32(TlR));
C=zeros(H,W,D,'uint16','gpuArray');
for d=1:D
    x1=zeros(H,W,'uint32','gpuArray'); x0=zeros(H,W,'uint32','gpuArray');
    x1(:,d:W)=bitxor(TgLg(:,d:W), TgRg(:,1:W-d+1));
    x0(:,d:W)=bitxor(TlLg(:,d:W), TlRg(:,1:W-d+1));
    pop=double(popcount24_gpu(x1))+double(popcount24_gpu(x0));
    Cc=uint16(round(pop*24/48)); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
wait(gpuDevice); tcost=toc(t0);
end