function [dispMat, Ssum] = sgm_4path_ref_p2(C, cfg)
% Same 4-path SGM recurrence as sgm_4path_ref, but P2 may be:
%  - cfg.P2map (H x W): per-pixel P2 (texture-adaptive), or
%  - cfg.use_edge: per-path P2 = low + (high-low) if |I(p)-I(prev)| < thr,
%    optionally combined with cfg.use_map: low + (P2map-low)*(edge_similar).
H=cfg.H; W=cfg.W; D=cfg.D; P1=cfg.P1; INVALID=cfg.INVALID;
use_map=isfield(cfg,'use_map') && cfg.use_map;
use_edge=isfield(cfg,'use_edge') && cfg.use_edge;
if use_map, P2map=cfg.P2map; else P2map=24*ones(H,W); end
if use_edge, I=double(cfg.I); low=cfg.p2low; high=cfg.p2high; thr=cfg.edge_thr; else low=0; high=0; thr=0; end
if ~use_map && ~use_edge, P2map=cfg.P2*ones(H,W); end
% per path effective P2 (H x W); boundary defaults low/base
if use_edge
  if use_map
    base=low+(P2map-low); % map high already includes low
  else
    base=high*ones(H,W);
  end
  p2L=low*ones(H,W); p2D1=low*ones(H,W); p2V=low*ones(H,W); p2D2=low*ones(H,W);
  p2L(:,2:W)=low+(base(:,2:W)-low).*(abs(I(:,2:W)-I(:,1:W-1))<thr);
  p2D1(2:H,2:W)=low+(base(2:H,2:W)-low).*(abs(I(2:H,2:W)-I(1:H-1,1:W-1))<thr);
  p2V(2:H,:)=low+(base(2:H,:)-low).*(abs(I(2:H,:)-I(1:H-1,:))<thr);
  p2D2(2:H,1:W-1)=low+(base(2:H,1:W-1)-low).*(abs(I(2:H,1:W-1)-I(1:H-1,2:W))<thr);
else
  p2L=P2map; p2D1=P2map; p2V=P2map; p2D2=P2map;
end
Ssum=zeros(H,W,D,'uint32');
% Lr0 left
Lr0prev=zeros(1,D);
for r=1:H
  Crow=double(squeeze(C(r,:,:)));
  for c=1:W
    if c==1, prev=zeros(1,D); else, prev=Lr0prev; end
    curr=Crow(c,:)+transition_vec(prev,P1,p2L(r,c),INVALID);
    Lr0prev=curr; Ssum(r,c,:)=Ssum(r,c,:)+reshape(uint32(curr),[1 1 D]);
  end
end
% Lr1 up-left
prevrow=zeros(W,D);
for r=1:H
  Crow=double(squeeze(C(r,:,:)));
  if r==1, curr=Crow; else, prev=[zeros(1,D); prevrow(1:end-1,:)]; curr=Crow+transition_mat(prev,P1,p2D1(r,:).',INVALID); end
  prevrow=curr; Ssum(r,:,:)=Ssum(r,:,:)+uint32(reshape(curr,[1 W D]));
end
% Lr2 vertical up
prevrow=zeros(W,D);
for r=1:H
  Crow=double(squeeze(C(r,:,:)));
  if r==1, curr=Crow; else, curr=Crow+transition_mat(prevrow,P1,p2V(r,:).',INVALID); end
  prevrow=curr; Ssum(r,:,:)=Ssum(r,:,:)+uint32(reshape(curr,[1 W D]));
end
% Lr3 up-right
prevrow=zeros(W,D);
for r=1:H
  Crow=double(squeeze(C(r,:,:)));
  if r==1, curr=Crow; else, prev=[prevrow(2:end,:); zeros(1,D)]; curr=Crow+transition_mat(prev,P1,p2D2(r,:).',INVALID); end
  prevrow=curr; Ssum(r,:,:)=Ssum(r,:,:)+uint32(reshape(curr,[1 W D]));
end
[~,dispMat]=min(Ssum,[],3); dispMat=uint16(dispMat-1);
end

function T=transition_vec(prev,P1,P2,INVALID)
D=numel(prev); minprev=min(prev); T=prev-minprev;
T=min(T,[INVALID,prev(1:end-1)-minprev+P1]);
T=min(T,[prev(2:end)-minprev+P1,INVALID]);
T=min(T,P2); T=max(T,0);
end

function T=transition_mat(prev,P1,P2,INVALID)
[W,D]=size(prev); minprev=min(prev,[],2); T=prev-minprev;
T=min(T,[INVALID*ones(W,1),prev(:,1:end-1)-minprev+P1]);
T=min(T,[prev(:,2:end)-minprev+P1,INVALID*ones(W,1)]);
T=min(T,P2); T=max(T,0);
end