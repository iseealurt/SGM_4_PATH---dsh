function C = cost_ternary(Lc1,Lc0,Rc1,Rc0,cfg)
% Lc1/Rc1 = > center+t, Lc0/Rc0 = < center-t bit masks (24-bit)
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID;
C=zeros(H,W,D,'uint16');
for d=1:D
 x1=zeros(H,W,'uint64'); x0=zeros(H,W,'uint64');
 x1(:,d:W)=bitxor(Lc1(:,d:W),Rc1(:,1:W-d+1));
 x0(:,d:W)=bitxor(Lc0(:,d:W),Rc0(:,1:W-d+1));
 pop=double(popcount64(x1))+double(popcount64(x0));
 Cc=uint16(round(pop*24/48)); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
end