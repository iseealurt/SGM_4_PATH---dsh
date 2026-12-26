function [dispMat, Ssum, tsgm] = sgm_4path_gpu(C, cfg)
% GPU 4-path SGM matching sgm_4path_ref semantics; P2 scalar (cfg.P2) or
% per-pixel cfg.P2map (HxW, double/uint16, CPU or gpuArray).
% Speed note: Lr1/Lr2/Lr3 are updated together in one row loop to reduce
% MATLAB gpuArray kernel-launch overhead (480 row iterations instead of 3x480).
t0=tic; H=cfg.H; W=cfg.W; D=cfg.D; P1=cfg.P1; INVALID=cfg.INVALID;
if isfield(cfg,'P2map') && ~isempty(cfg.P2map)
    P2m=gpuArray(double(cfg.P2map));
else
    P2m=cfg.P2;
end
Cg=gpuArray(C);
Ssum=zeros(H,W,D,'uint32','gpuArray');
% Lr0 left (640 column iterations, H rows vectorized)
prev=zeros(H,D,'double','gpuArray');
for c=1:W
    Crow=reshape(double(Cg(:,c,:)),H,D);
    if isscalar(P2m), p2=P2m; else, p2=P2m(:,c); end
    curr=Crow + trans_gpu(prev,P1,p2,INVALID);
    prev=curr; Ssum(:,c,:)=Ssum(:,c,:)+reshape(uint32(curr),H,1,D);
end
% Lr1 up-left / Lr2 up / Lr3 up-right combined row loop
p1prev=zeros(W,D,'double','gpuArray');
p2prev=zeros(W,D,'double','gpuArray');
p3prev=zeros(W,D,'double','gpuArray');
zD=zeros(1,D,'double','gpuArray');
for r=1:H
    Crow=reshape(double(Cg(r,:,:)),W,D);
    if r==1
        c1=Crow; c2=Crow; c3=Crow;
    else
        if isscalar(P2m), p2=P2m; else, p2=P2m(r,:)'; end
        pp1=[zD; p1prev(1:W-1,:)];
        pp3=[p3prev(2:W,:); zD];
        c1=Crow + trans_gpu(pp1,P1,p2,INVALID);
        c2=Crow + trans_gpu(p2prev,P1,p2,INVALID);
        c3=Crow + trans_gpu(pp3,P1,p2,INVALID);
    end
    p1prev=c1; p2prev=c2; p3prev=c3;
    Ssum(r,:,:)=Ssum(r,:,:)+reshape(uint32(c1+c2+c3),1,W,D);
end
[~,md]=min(Ssum,[],3); dispMat=uint16(md-1);
wait(gpuDevice); tsgm=toc(t0);
end

function T = trans_gpu(prev,P1,P2,INVALID)
H=size(prev,1); D=size(prev,2);
minprev=min(prev,[],2); T=prev-minprev;
cand=cat(2, INVALID*ones(H,1,'double','gpuArray'), prev(:,1:D-1)-minprev+P1);
T=min(T,cand);
cand=cat(2, prev(:,2:D)-minprev+P1, INVALID*ones(H,1,'double','gpuArray'));
T=min(T,cand);
if isscalar(P2)
    T=min(T,P2);
elseif numel(P2)==H
    T=min(T, repmat(P2,1,D));
elseif numel(P2)==D
    T=min(T, repmat(P2,H,1));
else
    error('bad P2 shape');
end
T=max(T,0);
end