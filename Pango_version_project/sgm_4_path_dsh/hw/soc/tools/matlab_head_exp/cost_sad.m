function C = cost_sad(L,R,cfg,win)
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID; k=ones(win,win)/(win*win);
Ld=double(L); Rd=double(R); C=zeros(H,W,D,'uint16');
for d=1:D
 diff=zeros(H,W); diff(:,d:W)=abs(Ld(:,d:W)-Rd(:,1:W-d+1));
 m=imfilter(diff,k,'replicate'); Cc=uint16(round(min(m,24))); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
end