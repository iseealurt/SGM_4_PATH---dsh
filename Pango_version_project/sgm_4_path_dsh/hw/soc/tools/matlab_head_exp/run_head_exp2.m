function run_head_exp2()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); outDir=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_head_exp'); if ~exist(outDir,'dir'), mkdir(outDir); end
ACC=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_stereoparams_rect_lut'); L0=imread(fullfile(ACC,'rect_left_gray.png')); R0=imread(fullfile(ACC,'rect_right_gray.png'));
ML=imread(fullfile(ACC,'rect_left_mask.png'))>0; MR=imread(fullfile(ACC,'rect_right_mask.png'))>0;
cfg=struct('H',480,'W',640,'D',64,'CBITS',24,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
dRef=disparitySGM(L0,R0,'DisparityRange',[0 64],'UniquenessThreshold',0); refv=~isnan(dRef);
G=im2double(L0); Gs=imgaussfilt(G,2.0); G2=imgaussfilt(G.^2,2.0); S=sqrt(max(G2-Gs.^2,0));
WT1=ML & MR & (S<0.015); WT2=ML & MR & (S<0.025);
% raw & gaussian images
Lg=uint8(imgaussfilt(L0,1.2)); Rg=uint8(imgaussfilt(R0,1.2));
L0u=L0; R0u=R0;
C5L=census_gen(L0u,2); C5R=census_gen(R0u,2);
C5Lg=census_gen(Lg,2); C5Rg=census_gen(Rg,2);
% ternary codes on raw and gaussian
function [Cg,Cl]=ternary_codes(img,t)
 [h,w]=size(img); P=zeros(h+4,w+4,'uint8'); P(3:h+2,3:w+2)=img; Cg=zeros(h,w,'uint64'); Cl=zeros(h,w,'uint64'); bp=23;
 for dr=-2:2, for dc=-2:2, if dr==0&&dc==0, continue; end
   N=P((1:h)+2+dr,(1:w)+2+dc); Cg=bitor(Cg,bitshift(uint64(N>img+t),bp)); Cl=bitor(Cl,bitshift(uint64(N+t<img),bp)); bp=bp-1;
 end, end
 Cg(1:2,:)=0; Cg(end-1:end,:)=0; Cg(:,1:2)=0; Cg(:,end-1:end)=0; Cl(1:2,:)=0; Cl(end-1:end,:)=0; Cl(:,1:2)=0; Cl(:,end-1:end)=0;
end
[TgL,TlL]=ternary_codes(L0u,2); [TgR,TlR]=ternary_codes(R0u,2);
[TgLg,TlLg]=ternary_codes(Lg,2); [TgRg,TlRg]=ternary_codes(Rg,2);
% rank transform 5x5
function Rt=rank_transform(img)
 [h,w]=size(img); P=zeros(h+4,w+4,'uint8'); P(3:h+2,3:w+2)=img; Rt=zeros(h,w,'uint8');
 for dr=-2:2, for dc=-2:2, if dr==0&&dc==0, continue; end
   N=P((1:h)+2+dr,(1:w)+2+dc); Rt=Rt+uint8(N<img);
 end, end
 Rt(1:2,:)=0; Rt(end-1:end,:)=0; Rt(:,1:2)=0; Rt(:,end-1:end)=0;
end
RtL=rank_transform(L0u); RtR=rank_transform(R0u);
names={}; Cmat={};
% AD-Census weights
for alpha=[0.5 0.3 0.8]
 names{end+1}=sprintf('AD-census_a%.1f',alpha); Cmat{end+1}=cost_hybrid(C5L,C5R,L0u,R0u,cfg,'ad',alpha,24);
end
% gaussian + AD-census
for alpha=[0.7 0.5]
 C=round(alpha*double(cost_hamming(C5Lg,C5Rg,cfg,24)) + (1-alpha)*double(cost_ad_only(Lg,Rg,cfg,24)));
 names{end+1}=sprintf('gauss1.2+AD-a%.1f',alpha); Cmat{end+1}=uint16(C);
end
% ternary
names{end+1}='ternary_t2_raw'; Cmat{end+1}=cost_ternary(TgL,TlL,TgR,TlR,cfg);
names{end+1}='ternary_t2_gauss1.2'; Cmat{end+1}=cost_ternary(TgLg,TlLg,TgRg,TlRg,cfg);
% SAD 5x5 / 9x9
names{end+1}='SAD_5x5'; Cmat{end+1}=cost_sad(L0u,R0u,cfg,5);
names{end+1}='SAD_9x9'; Cmat{end+1}=cost_sad(L0u,R0u,cfg,9);
names{end+1}='rank5x5'; Cmat{end+1}=cost_rank(RtL,RtR,cfg);
for i=1:numel(names)
 [dm,Sm]=sgm_4path_ref(Cmat{i},cfg); r=sgm_backend_ref(Sm,cfg); eval_and_save(names{i},r,dm,dRef,WT1,WT2,outDir,sprintf('w%02d',i));
end
end

function C = cost_ad_only(A,B,cfg,cap)
H=cfg.H; W=cfg.W; D=cfg.D; INVALID=cfg.INVALID; C=zeros(H,W,D,'uint16');
for d=1:D
 extra=zeros(H,W); extra(:,d:W)=min(abs(double(A(:,d:W))-double(B(:,1:W-d+1))),cap);
 Cc=uint16(round(extra*24/cap)); Cc(:,1:d-1)=uint16(INVALID); C(:,:,d)=Cc;
end
end

function eval_and_save(nm,r,dm,dRef,WT1,WT2,outDir,tag)
dfin=double(r.disp_final)/16; dmm=double(dm); ref=double(dRef); ok=~isnan(ref);
m1=WT1&ok; m2=WT2&ok; err=abs(dfin-ref);
rawv=mean(r.valid_raw(m1)); low=mean(r.confidence(m1)<8); mae=mean(err(m1)); medae=median(err(m1)); p1=mean(err(m1)<=1); p2=mean(err(m1)<=2);
mae2=mean(err(m2)); p1_2=mean(err(m2)<=1); mraw=WT1&ok&r.valid_raw; rawmae=mean(err(mraw)); rawmed=median(err(mraw)); rawp1=mean(err(mraw)<=1); rawp2=mean(err(mraw)<=2); gxall=mean(mean(abs(diff(dmm,1,2))));
fprintf('RESULT %-20s WTraw=%5.1f%% WTlow=%5.1f%% WT_MAE=%5.2f WT_Med=%5.2f WT<=1px=%5.1f%% WT<=2px=%5.1f%% | WTbroad_MAE=%5.2f <=1=%5.1f%% | ALLgrad=%5.2f | RAWvalidacc: MAE=%5.2f Med=%5.2f <=1=%5.1f%% <=2=%5.1f%%\n',nm,100*rawv,100*low,mae,medae,100*p1,100*p2,mae2,100*p1_2,gxall,rawmae,rawmed,100*rawp1,100*rawp2);
vis=uint8(255*min(max(dmm/63,0),1)); imwrite(ind2rgb(vis+1,jet(256)),fullfile(outDir,[tag '_' nm '_wta.png']));
visf=uint8(255*min(max(dfin/63,0),1)); imwrite(ind2rgb(visf+1,jet(256)),fullfile(outDir,[tag '_' nm '_filled.png']));
end