function C = cost_hamming(Lc,Rc,cfg,nbits)
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID; scale=24/nbits;
C=zeros(H,W,D,'uint16');
for d=1:D
 x=zeros(H,W,'uint64');
 x(:,d:W)=bitxor(Lc(:,d:W),Rc(:,1:W-d+1));
 pop=double(popcount64(x));
 Cc=uint16(round(pop*scale));
 Cc(:,1:d-1)=uint16(INVALID);
 C(:,:,d)=Cc;
end
end