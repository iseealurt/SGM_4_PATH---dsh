function C = cost_hybrid(Lc,Rc,A,B,cfg,mode,alpha,cap)
% mode 'ad' or 'grad'; A/B uint8 images or gradient double maps
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID;
C=zeros(H,W,D,'uint16');
for d=1:D
 x=zeros(H,W,'uint64');
 x(:,d:W)=bitxor(Lc(:,d:W),Rc(:,1:W-d+1));
 pop=double(popcount64(x));
 extra=zeros(H,W);
 extra(:,d:W)=min(abs(double(A(:,d:W))-double(B(:,1:W-d+1))),cap);
 Cc=uint16(round(alpha*pop + (1-alpha)*extra*24/cap));
 Cc(:,1:d-1)=uint16(INVALID);
 C(:,:,d)=Cc;
end
end