function C = cost_rank(Lr,Rr,cfg)
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID; C=zeros(H,W,D,'uint16');
for d=1:D
 diff=zeros(H,W); diff(:,d:W)=abs(double(Lr(:,d:W))-double(Rr(:,1:W-d+1)));
 Cc=uint16(round(diff*24/24)); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
end